import BeamCore
import Foundation
import Observation
import Synchronization
import BeamMatrix
#if os(iOS)
import UIKit
#endif

/// 这次验证的对象：自己账号的另一台设备，还是聊天里的好友。
enum VerificationTarget: Equatable {
    case ownDevice
    case peer(userID: String, name: String)
}

/// 一次设备验证走到哪了。
enum VerificationStep: Equatable {
    /// 这边发起了，等另一台设备点“接受”。
    case waitingForOtherDevice
    /// 双方接上了，正在准备比对。
    case preparing
    case comparing(VerificationCodes)
    /// 这边点了“一样”，等另一台设备也确认。
    case confirming
    case done
    case failed(String)

    /// 结束了（成功或失败），不用再告诉对方取消。
    var isOver: Bool {
        switch self {
        case .done, .failed: true
        default: false
        }
    }
}

/// 再添一把通行密钥时，第 1 步在内存中解出的备份密钥及绑定上下文（绝不展示、不落盘）。
/// 第 2 步必须核对同一会话、同一账号与同一个 4S 密钥 ID，防止跨设备轮换竞态（Codex 审查）。
struct UnlockedPasskeyRecovery: Sendable {
    let recoveryKey: String
    let secretStorageKeyID: String
    let userID: String
    let sessionGeneration: Int
}

/// 通行密钥找回记录的检查结果（直接向服务器查询，不依赖本机同步缓存）。
enum PasskeyRecoveryAvailability: Equatable {
    /// 正在向服务器查询。
    case checking
    /// 这个安装包不支持通行密钥（免签预览包、暂未签名的 Mac 包）。
    case unsupported
    /// 服务器上还没有保存过通行密钥记录。
    case none
    /// 有和当前恢复密码对得上的通行密钥记录。
    case available([PasskeyRecoveryRecord])
    /// 服务器上有记录，但恢复密码已经换过新的，旧记录已失效。
    case outdated
    /// 服务器上的记录来自更新版本的 Beam。
    case newerVersion
    /// 暂时连不上服务器，不确定有没有。
    case unreachable
}

/// 整个 App 的状态：当前账号、聊天列表、聊天记录备份状态。界面只通过它碰 Matrix。
@MainActor
@Observable
final class AppModel {
    private(set) var session: SessionInfo? {
        didSet { accountIDs.use(session) }
    }
    /// 自己和别人的账户 ID。
    let accountIDs: AccountIDs
    /// 聊天备份（Matrix 4S）的状态：隐私和安全页、聊天页顶部提醒都看它。
    private(set) var recovery: RecoveryStatus = .unknown
    /// 服务器上通行密钥备份的状态（只存内存，用于提醒和退出风险检查）。
    private(set) var passkeyState: PasskeyRecoveryAvailability = PasskeyService.isSupported ? .checking : .unsupported
    /// 刚开启或刚重置但还没完成通行密钥封存的内存明文（绝不在界面展示、不落盘；保存成功后立即清空）。
    private(set) var unsavedRecoveryKey: String?
    /// `unsavedRecoveryKey` 对应的 4S 密钥 ID：存通行密钥前核对它还没被别的设备换掉（Codex 审查）。
    @ObservationIgnored private var unsavedRecoveryKeyID: String?
    /// 正在开启或重置通行密钥（同一时间只做一件）。
    private(set) var isChangingRecovery = false
    /// 通行密钥丢了、正在重置加密身份（从开始到新的通行密钥待保存，或者取消）。
    private(set) var isResettingIdentity = false
    /// 新账号注册后引导开启通行密钥：主界面看到它就弹一次（在哪一栏都弹）。
    private(set) var presentsRecoverySetup = false
    /// 重置 4S 密钥后在后台清理过期通行密钥记录的任务：写入或移除前先等它收尾，不撞车。
    @ObservationIgnored private var passkeyCleanupTask: Task<Void, Never>?
    /// 登录页顶部的一句提醒，比如服务器说令牌失效、被退出了。
    private(set) var signInNotice: String?
    /// 启动时钥匙串读不出来（不等于没登录）：盖一页让用户重试或明确放弃，不直接进登录页。
    private(set) var restoreProblem: RestoreProblem?
    /// “再试一次”还是读不出来的次数（界面据此震一下、说一句）。
    private(set) var restoreRetryFailed = 0
    private(set) var isSigningOut = false
    /// Beam 的服务器开了苹果登录、这个包也签上了：登录页显示“通过 Apple 继续”。
    /// 上次问到的记在本机，首屏一开始就有，不会过一会儿才跳出来。
    private(set) var offersApple = AppleSignIn.isSupported
        && (UserDefaults.standard.object(forKey: AppModel.offersAppleKey) as? Bool ?? true)
    /// 现在的账号关联了苹果没有；还没问到、服务器没开是 nil。
    private(set) var appleLinked: Bool?
    private static let offersAppleKey = "apple.offered"
    private static let appleNameKey = "apple.name"
    /// 旧版本登录的账号：本机的聊天数据库没加密（那时还没有数据库密钥，SDK 没法给已有的库补加密）。
    /// “我”页提示重新登录一次，新登录会生成密钥、建加密的库（#17）。
    private(set) var storeUnencrypted = false
    /// 聊天列表（不含“我的设备”），按最近活动排。
    private(set) var rooms: [RoomSummary] = []
    /// 聊天列表是不是已经有准了：收到过聊天，或者同步连上过 / 确定连不上。
    /// 之前列表是空的只是还没载入，不能说“还没有聊天”（冷启动会先闪一下）。
    private(set) var roomsSettled = false
    /// 服务器的管理房间（只有管理员有），不在聊天列表里，放“我 → 高级”。
    /// 要服务器确认过：别名 `#admins:服务器` 确实指向它、自己确实是管理员（`checkServerConsole`）。
    private(set) var serverConsole: RoomSummary?
    /// 服务器确认过的管理房间 ID；没确认（不是管理员、还没问、问不到）是 nil。
    private var verifiedConsoleID: String?
    /// 上次问服务器的时间：问不到（断网）时过一会儿再问，不每次列表一变就问。
    private var consoleCheckedAt: ContinuousClock.Instant?
    private var isCheckingConsole = false
    /// 冷却期内被跳过、或者没问成时排的一次补问（同一时间只排一个）。
    @ObservationIgnored private var consoleRetry: Task<Void, Never>?
    /// 聊天连不上时的一句话（聊天页顶部显示），连上了是 nil。
    private(set) var chatProblem: String?
    /// 通话没打成的原因（没给麦克风权限这类），主界面顶上说一声。
    var callNotice: String?
    /// 自己的姓名和头像（“我”页顶部）。
    private(set) var profile = OwnProfile()
    /// 改了但还没传到服务器的姓名（没网、服务器没回）：界面先显示它，连上后自动重试。
    /// 按账号存在 UserDefaults 里，App 被杀掉重开也还会接着传。
    private(set) var pendingName: String?
    /// 上一次传姓名失败了（“我”页显示一行蓝字，点了重试）。
    private(set) var nameSyncFailed = false
    /// 登录后的聊天服务；没登录是 nil。
    private(set) var chat: (any ChatService)?

    @ObservationIgnored let matrix: any MatrixSession
    typealias ChatFactory = @MainActor (MatrixCredentials, CredentialVault?) -> any ChatService
    @ObservationIgnored private let makeChat: ChatFactory
    /// 正在进行的那次核对令牌：同时来的都等它的结果，不各自返回“没核对”（#118 第二轮：SDK 报认证错误时
    /// 正赶上回到前台的核对，以前直接拿到 nil、进了“输入密码”，那次核对随后说令牌有效也撤不回来）。
    @ObservationIgnored private var validation: Task<SessionValidation?, Never>?
    @ObservationIgnored private var roomsTask: Task<Void, Never>?
    @ObservationIgnored private var profileTask: Task<Void, Never>?
    @ObservationIgnored private var recoveryTask: Task<Void, Never>?
    @ObservationIgnored private var authTask: Task<Void, Never>?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    /// 每个会话打了没发的字（`ChatRoute.draftKey` → 草稿）：离开会话再回来还在，聊天列表那一行写“草稿：…”。
    /// 只在内存里，App 关掉就没了：本机聊天库是加密的，草稿写进 UserDefaults 反倒是明文。
    private(set) var drafts: [String: String] = [:]

    func setDraft(_ text: String, for key: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        drafts[key] = trimmed.isEmpty ? nil : text
    }
    /// 聊天服务最近报的同步状态（会话页标题下面的连接状态看它）；还没报过、已经退出是 nil。
    private(set) var syncStatus: SyncStatus?
    /// 现在前台有哪些窗口（iPad 多窗口 / Mac 窗口记账）：iPhone 上最后一个退到后台才停同步。
    @ObservationIgnored private var activeScenes: Set<UUID> = []
    #if os(macOS)
    /// Mac 系统是否正在休眠（或 App 正在退出）：只有这时才停同步，最小化、隐藏、全关窗继续同步收本地通知。
    @ObservationIgnored private var isSystemSleeping = false
    /// Mac 本地通知规划器：冷启动先建基线不弹窗，首次连上同步后武装。
    @ObservationIgnored private var localNotifications = LocalNotificationPlanner()
    /// 首次连上服务器后延迟武装的任务（让正在排队转换的首轮同步批次先落入基线）。
    @ObservationIgnored private var armNotificationsTask: Task<Void, Never>?
    #endif
    /// 软退出：令牌被服务器作废了，但本机数据还在，等用户重新输入密码（主界面上盖一层）。
    private(set) var needsPassword = false
    /// 账号被服务器管理员锁定了：聊天服务停着（库不删），整页换成“账号被锁定”，能再检查一次或退出。
    private(set) var accountLocked = false
    /// 点“再检查一次”还是锁着就加一，界面给一下错误触感、换句话说。
    private(set) var lockCheckFailed = 0
    /// 换了一个聊天服务（重新输入密码后）就加一：主界面按它重建，旧会话页不再拿着旧的连接。
    private(set) var sessionGeneration = 0
    /// 正在替哪个聊天服务传姓名（退出后换了账号，旧的那次传完不能动新账号的状态）。
    @ObservationIgnored private var pushingNameFor: (any ChatService)?
    /// 扫码登录（电脑）时已经建好、登录好的聊天服务：startChat 直接用它，不再建一个。
    @ObservationIgnored private var prebuiltChat: (deviceID: String, service: any ChatService)?
    /// 服务器支持扫码登录电脑：手机上才显示“扫码登录电脑”。
    private(set) var supportsQRLogin = false
    /// 这台设备验证了没有：没验证时聊天页顶部提醒去验证。
    private(set) var deviceVerification: DeviceVerification = .unknown
    /// 自己的另一台设备发来的验证请求，等用户回答（主界面弹窗）。
    private(set) var incomingVerification: VerificationRequest?
    /// 拒过的人在冷却期内再发验证请求不弹（第二轮审查：群里的陌生人能一直发）。
    @ObservationIgnored private var verificationDeclines = VerificationDeclines()
    /// 正在进行的验证，nil 是没有。
    private(set) var verification: VerificationStep?
    /// 正在验证的是自己的另一台设备还是好友。
    private(set) var verificationTarget: VerificationTarget = .ownDevice
    /// 这次验证是另一台设备发起、这边接受的（主界面弹 Sheet）；这边发起的在“验证这台设备”的 Sheet 里走。
    private(set) var verificationIsIncoming = false
    /// 第几次发起验证：发请求期间关了页面、又开了新的一次时，分得清是哪一次。
    @ObservationIgnored private var verificationRound = 0
    /// 用户关掉的是哪一轮（关掉时 `verificationRound` 也加一，旧一轮晚到的结果都作废）。
    @ObservationIgnored private var closedVerificationRound = -1
    @ObservationIgnored private var verificationStatusTask: Task<Void, Never>?
    @ObservationIgnored private var verificationEventsTask: Task<Void, Never>?

    /// 钥匙串里有上次登录的令牌就直接进主界面，不等联网（后台再核对）。
    /// `makeChat` 只有测试才换（BeamMacTests）。
    init(matrix: any MatrixSession, makeChat: @escaping ChatFactory = AppModel.makeChatService) {
        self.matrix = matrix
        self.makeChat = makeChat
        accountIDs = AccountIDs(matrix: matrix)
        // 上次没发完的副本、旧版本的下载目录：这时还没有在发的东西，整个清掉。
        OutgoingFiles.sweep()
        Self.cleanLegacyRecoveryKeyExports()
        // 凭据作废、退出后没删干净的旧库（里面有聊天库和解密过的附件）：删掉（#69）。
        // 正在用的那个不在名单里（`RESTMatrixSession` 读到凭据时已经从名单里拿掉了）。
        Self.removeAbandonedStores()
        session = matrix.restoredSession
        // 构造里赋值不走 didSet。
        accountIDs.use(session)
        switch matrix.restoreProblem {
        case .keychainUnreadable:
            restoreProblem = .keychainUnreadable
        case .tokensNotSaved:
            signInNotice = String(localized: "上次换的登录凭据没存好，为了账号安全请重新登录")
        case nil:
            break
        }
        if let session { pendingName = UserDefaults.standard.string(forKey: Self.pendingNameKey(session)) }
        if session != nil { Task { await startChat() } }
        // APNs 给了（新的）token、通知权限变了：注册或删掉推送。
        PushNotifications.shared.onChange = { [weak self] in
            Task { await self?.reconcilePush() }
        }
        // 断网又连上时，把没传成的姓名再传一次（同步自己会重连，但不经过这里）。
        Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: NetworkStatus.didReconnect) {
                // 网络回来了：按当前平台同步条件马上重连（iPhone 有前台窗口才连；Mac 未休眠时即使最小化/关窗也连），再补传姓名。
                guard let self, self.shouldSync else { continue }
                await self.startChat()
                await self.pushPendingName()
            }
        }
    }

    /// 启动时用的那一个：凭据存钥匙串。UI 测试（截图）可以让它直接以演示账号登录，
    /// 或用只在内存里的凭据（每次从干净的登录页开始）。
    static func launch() -> AppModel {
        #if DEBUG
        if let session = UITestLaunch.signedInSession {
            return AppModel(matrix: PlaceholderMatrixSession(signedIn: session))
        }
        if UITestLaunch.isActive {
            return AppModel(matrix: RESTMatrixSession(store: InMemoryCredentialStore(), deviceName: deviceName))
        }
        #endif
        return AppModel(matrix: RESTMatrixSession(store: SharedContainer.credentialStore(), deviceName: deviceName))
    }

    /// 在“已登录的设备”里显示的名字。
    private static var deviceName: String {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad ? "Beam iPad" : "Beam iPhone"
        #else
        "Beam Mac"
        #endif
    }

    func signIn(_ request: SignInRequest) async throws {
        adopt(try await matrix.signIn(request))
    }

    /// `name` 是别人看到的姓名，可以是空的；和改姓名一样先记下来，连上了再传。
    func register(_ request: RegisterRequest, name: String) async throws {
        finishRegistration(try await matrix.register(request), name: name)
    }

    /// 上次其实注册成了、只是回应丢了（断网）：再注册会说账户 ID 被占。拿刚填的邮箱和密码登一下，登得上就是自己的，
    /// 照新账号接着设。登不上返回 false。
    func finishLostRegistration(email: String, password: String, on homeserver: URL, name: String) async throws -> Bool {
        do {
            finishRegistration(
                try await matrix.signIn(SignInRequest(homeserver: homeserver, account: .email(email), password: password)), name: name)
            return true
        } catch MatrixAccountError.wrongEmailOrPassword {
            return false
        }
    }

    private func finishRegistration(_ info: SessionInfo, name: String) {
        // 新账号：等加密准备好就自动开恢复密码（见 continueRecoverySetup）。记在磁盘上，断网、被杀掉下次接着设。
        UserDefaults.standard.set(true, forKey: Self.recoverySetupKey(info))
        if !name.isEmpty { UserDefaults.standard.set(name, forKey: Self.pendingNameKey(info)) }
        adopt(info)
    }

    /// 电脑扫码登录成功：存凭据，用登录时那个 Client 接着同步。存不进（另一个窗口抢先登录了、钥匙串坏了）
    /// 就作废这次的令牌、删掉刚建的库。
    func adoptQRLogin(_ result: QRLoginResult) async throws {
        let info: SessionInfo
        do {
            info = try await matrix.adoptQRLogin(result.credentials)
        } catch {
            await result.service.wipe()
            throw error
        }
        prebuiltChat = (result.credentials.deviceID, result.service)
        adopt(info)
    }

    // MARK: 苹果登录

    /// 只认 Beam 自己的服务器：苹果的身份令牌是发给这个 App 的，自己搭的服务器核对不了。
    func refreshAppleOffer() async {
        #if DEBUG
        if UITestLaunch.showsApple {
            offersApple = true
            return
        }
        #endif
        guard AppleSignIn.isSupported, let url = SignInModel.defaultServerURL,
              let offered = await matrix.supportsApple(server: SignInModel.defaultServer, on: url) else { return }
        offersApple = offered
        UserDefaults.standard.set(offered, forKey: Self.offersAppleKey)
    }

    func refreshAppleLink() async {
        guard let asking = session, asking.homeserver == SignInModel.defaultServerURL,
              let linked = try? await matrix.hasLinkedApple(), session == asking else { return }
        appleLinked = linked
    }

    // MARK: 邮箱

    /// 登录用的邮箱。`address` 是 nil 就是还没绑。
    struct BoundEmail: Equatable { var address: String? }

    /// 没问到、或者服务器不用邮箱登录，都是 nil。
    private(set) var boundEmail: BoundEmail?

    func refreshEmail() async {
        guard let asking = session, let support = try? await matrix.emailSupport(on: asking.homeserver), support.signsIn else { return }
        do {
            let address = try await matrix.boundEmail()
            guard session == asking else { return }
            boundEmail = BoundEmail(address: address)
        } catch {
            // 没问到就留着上次的，下次进“我”页再问。
        }
    }

    func changeEmail(password: String, proof: EmailProof) async throws {
        let address = try await matrix.changeEmail(password: password, proof: proof)
        boundEmail = BoundEmail(address: address)
    }

    /// 账户 ID 显示给人看的写法：和我同一台服务器的只写 `@lin`，别的服务器上的写全。
    func handle(_ userID: String) -> String { accountIDs.handle(userID) }

    /// 刚打开的私聊标题先写什么：列表里有就用那个姓名，没有先写账户 ID，会话加载好会换掉。
    func name(of user: MatrixUserID, in roomID: String) -> String {
        rooms.first { $0.id == roomID }?.name ?? handle(user.description)
    }

    /// 自己的二维码、分享链接。
    var contactLink: URL? { session.map { $0.userID.contactLink(username: accountIDs.ownForLink) } }

    /// 弹苹果登录，让服务器核对。用户取消抛 `CancellationError`。
    func confirmWithApple() async throws -> AppleIdentity {
        guard let url = SignInModel.defaultServerURL else { throw MatrixAccountError.appleRejected }
        let challenge = try await matrix.appleChallenge(server: SignInModel.defaultServer, on: url)
        let grant = try await AppleSignIn.shared.authorize(nonce: challenge.nonce)
        // 姓名只给这一次：先存着，中途退出 App 再来注册还用得上，登录后就删。
        // 连同是哪个 Apple 账号给的一起记：换了一个 Apple 账号再来，不能拿上一个人的名字注册。
        if session == nil {
            if let name = grant.name.flatMap(SignInModel.usableName) {
                UserDefaults.standard.set([grant.user, name], forKey: Self.appleNameKey)
            } else if UserDefaults.standard.stringArray(forKey: Self.appleNameKey)?.first != grant.user {
                UserDefaults.standard.removeObject(forKey: Self.appleNameKey)
            }
        }
        return try await matrix.confirmApple(
            challenge, identityToken: grant.identityToken, authorizationCode: grant.authorizationCode)
    }

    /// 苹果第一次授权时给的姓名，注册时直接用。
    var appleName: String? {
        guard let kept = UserDefaults.standard.stringArray(forKey: Self.appleNameKey), kept.count == 2 else { return nil }
        return kept[1]
    }

    /// 已有的账号关联上苹果，顺便登录。
    func signInByLinkingApple(_ identity: AppleIdentity, email: String, password: String) async throws {
        adopt(try await matrix.signInByLinkingApple(identity, email: email, password: password))
    }

    func signInWithApple(_ identity: AppleIdentity) async throws {
        adopt(try await matrix.signInWithApple(identity))
    }

    func registerWithApple(_ identity: AppleIdentity, username: String, invite: String?, name: String) async throws {
        finishRegistration(try await matrix.registerWithApple(identity, username: username, invite: invite), name: name)
    }

    func linkApple(password: String) async throws {
        try await matrix.linkApple(try await confirmWithApple(), password: password)
        appleLinked = true
    }

    /// 设登录密码，用苹果确认是本人，不用原来的密码。
    func setPasswordWithApple(_ new: String) async throws {
        try await matrix.setPassword(new, apple: try await confirmWithApple())
    }

    private func adopt(_ info: SessionInfo) {
        signInNotice = nil
        UserDefaults.standard.removeObject(forKey: Self.appleNameKey)
        appleLinked = nil
        boundEmail = nil
        session = info
        pendingName = UserDefaults.standard.string(forKey: Self.pendingNameKey(info))
        Task { await startChat() }
    }

    // MARK: 聊天

    /// 登录后建聊天服务、订阅聊天列表、开始同步。已经建了就只是重新开始同步（回到前台时）。
    func startChat() async {
        // 正在退出时（凭据已经清了、聊天服务正在删库）回到前台，不能再建服务。
        guard session != nil, !isSigningOut, !needsPassword else { return }
        NetworkStatus.shared.start()
        if chat == nil {
            guard let credentials = await matrix.credentials(), session != nil, !isSigningOut, chat == nil else {
                // 演示账号（UI 测试）没有凭据，聊天列表是空的。真账号没凭据就什么也不建，下次登录再建。
                #if DEBUG
                if UITestLaunch.signedInSession != nil, chat == nil {
                    chat = UnavailableChatService()
                    roomsSettled = true
                }
                #endif
                return
            }
            let service: any ChatService
            if let prebuilt = prebuiltChat, prebuilt.deviceID == credentials.deviceID {
                service = prebuilt.service
            } else {
                service = makeChat(credentials, matrix.vault)
            }
            prebuiltChat = nil
            storeUnencrypted = credentials.storeKey == nil
            chat = service
            #if os(iOS)
            CallCenter.shared.start(app: self, service: service, credentials: credentials)
            #endif
            #if os(macOS)
            localNotifications.reset()
            armNotificationsTask?.cancel()
            armNotificationsTask = nil
            // 确保这次登录有稳定的推送记号：点 Mac 本地通知时按它校验是不是当前登录会话。
            _ = PushSession.ensure()
            #else
            // 登录着，系统分享菜单才收东西。
            if SharedContainer.url != nil { ShareSession.ensure() }
            #endif
            roomsTask = Task { [weak self] in
                for await rooms in service.rooms() {
                    // 别名像管理房间、已加入的都不放进聊天列表；邀请（比如被提升为管理员）留在列表里，接受后再挪走。
                    // 能不能当管理房间打开（“我 → 高级 → 服务器管理”）要服务器确认过（checkServerConsole）。
                    guard let self else { return }
                    if !rooms.isEmpty { self.roomsSettled = true }
                    self.listedRooms = rooms.filter { !($0.isServerConsole && $0.membership == .joined) }
                    self.applyRoomChanges()
                    self.allRooms = rooms
                    self.updateBadge()
                    #if os(macOS)
                    self.handleMacNotifications(for: self.rooms)
                    #endif
                    self.updateServerConsole()
                    Task { await self.accountIDs.load(rooms.flatMap { [$0.directUserID, $0.inviterID].compactMap(\.self) }) }
                    if rooms.contains(where: { $0.isServerConsole && $0.membership == .joined }), self.verifiedConsoleID == nil {
                        Task { await self.checkServerConsole() }
                    }
                }
            }
            profileTask = Task { [weak self] in
                for await profile in service.ownProfile() {
                    self?.profile = profile
                    // 服务器那边已经是新姓名了（比如上次其实传成功了），就不用再传。
                    if let self, let pending = self.pendingName, profile.displayName == pending, self.pushingNameFor == nil {
                        self.setPendingName(nil)
                    }
                }
            }
            recoveryTask = Task { [weak self] in
                for await status in service.recoveryStatus() {
                    self?.recovery = status
                    Task { await self?.continueRecoverySetup() }
                }
            }
            // 同步的连接状态驱动聊天页顶部的“没连上服务器”、会话页标题下面的连接状态：服务自己重连成功后也会消失。
            syncTask = Task { [weak self] in
                for await status in service.syncStatus() {
                    guard let self else { return }
                    self.syncStatus = status
                    switch status {
                    case .online:
                        self.roomsSettled = true
                        self.chatProblem = nil
                        #if os(macOS)
                        self.scheduleArmMacNotifications(for: service)
                        #endif
                        Task { await self.continueRecoverySetup() }
                        Task { try? await self.accountIDs.refreshOwn() }
                        await self.pushPendingName()
                    case .offline:
                        self.roomsSettled = true
                        self.chatProblem = String(localized: "暂时连不上服务器，聊天记录稍后同步。点这里马上重试")
                    case .connecting:
                        break
                    }
                }
            }
            authTask = Task { [weak self] in
                for await isSoft in service.authErrors() {
                    await self?.handleAuthError(isSoft: isSoft, from: service)
                }
            }
            verificationStatusTask = Task { [weak self] in
                for await status in service.deviceVerification() {
                    self?.deviceVerification = status
                }
            }
            verificationEventsTask = Task { [weak self] in
                for await event in service.verificationEvents() {
                    self?.handle(event)
                }
            }
        }
        // 建服务、等凭据期间最后一个窗口退到后台了（iOS）或系统进入休眠了（Mac）：这里别再开同步（#118）。
        guard let chat, shouldSync else { return }
        do {
            try await chat.start()
            // start 期间退到后台（iOS）或进入休眠（Mac）：补停一次。
            guard shouldSync else {
                #if os(iOS)
                await pauseChat()
                #else
                await chat.stop()
                #endif
                return
            }
            chatProblem = nil
            Task { await reconcilePush() }
            await pushPendingName()
        } catch {
            chatProblem = String(localized: "暂时连不上服务器，聊天记录稍后同步。点这里马上重试")
        }
    }

    /// 点聊天列表顶上的“没连上服务器”：马上重连，连上了（或者等了 8 秒还没连上）才收起等待的小点。已经连着就直接收起。
    func reconnectNow() async {
        guard session != nil else { return }
        let deadline = ContinuousClock.now + .seconds(8)
        let current = chat
        // 重连本身（还没建好聊天服务时是整个启动）可能一直等到网络超时：放到旁边做，小点只等 8 秒。
        Task {
            if let current { await current.reconnect() } else { await startChat() }
        }
        while syncStatus != .online, current == nil || current === chat, ContinuousClock.now < deadline {
            // 下拉被取消（离开页面）：不再等。
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        }
    }

    // MARK: 推送

    /// 这次启动给哪个聊天服务注册过哪一条推送：同一条不重复注册（回到前台、重连都会走到 `startChat`）。
    @ObservationIgnored private var registeredPush: (service: ObjectIdentifier, registration: PushRegistration)?
    @ObservationIgnored private var isReconcilingPush = false
    /// 核对期间 token、权限又变了：做完这一轮再核对一次（不然会留着旧 token 的注册，Codex 审查）。
    @ObservationIgnored private var pushNeedsRecheck = false
    @ObservationIgnored private var lastBadge: Int?

    /// 让服务器上的推送注册和这台手机的现状一致（docs/M4.md“推送”）：
    /// - 给了通知权限、有 token：注册（每次启动一次）；token 换了、换了推送环境，新的注册成功后删掉旧的。
    /// - 在系统设置里关了通知：删掉服务器上的注册，不再经网关推（隐私政策里说的“关掉通知就不经过”）。
    /// 同一时间只跑一轮，期间又有变化就接着再来一轮。
    func reconcilePush() async {
        guard !isReconcilingPush else {
            pushNeedsRecheck = true
            return
        }
        isReconcilingPush = true
        defer { isReconcilingPush = false }
        repeat {
            pushNeedsRecheck = false
            await reconcilePushOnce()
        } while pushNeedsRecheck && session != nil && !isSigningOut
    }

    private func reconcilePushOnce() async {
        guard PushNotifications.supportsRemotePush, let chat, session != nil, !isSigningOut, !needsPassword, !accountLocked
        else { return }
        let push = PushNotifications.shared
        if push.authorization == .denied {
            registeredPush = nil
            if let last = PushRegistration.last() {
                PushRegistration.queueDeletion(pushkey: last.pushkey, appID: last.appID)
                PushRegistration.forget()
            }
            await drainPendingPushDeletions(using: chat)
            return
        }
        guard push.isAllowed, let token = push.token else { return }
        #if os(iOS)
        let deviceName = UIDevice.current.name
        #else
        let deviceName = Self.deviceName
        #endif
        let registration = PushRegistration(
            pushkey: Push.pushkey(token: token), appID: PushEnvironment.appID, session: PushSession.ensure(),
            deviceName: deviceName, language: Locale.preferredLanguages.first ?? "en")
        let activeTarget = PushRegistration.Target(pushkey: registration.pushkey, appID: registration.appID)
        if let done = registeredPush, done.service == ObjectIdentifier(chat), done.registration == registration {
            await drainPendingPushDeletions(using: chat, keeping: activeTarget)
            return
        }
        do {
            try await chat.registerPush(registration)
        } catch {
            return
        }
        // 注册期间退出了、换了服务：不记。
        guard chat === self.chat, session != nil, !isSigningOut else { return }
        registeredPush = (ObjectIdentifier(chat), registration)
        PushRegistration.removePendingDeletion(pushkey: registration.pushkey, appID: registration.appID)
        if let last = PushRegistration.last(), last.pushkey != registration.pushkey || last.appID != registration.appID {
            // 先记进待删再覆盖 last：删旧的失败或中途退出了，下次回前台仍会补删（Codex 审查）。
            PushRegistration.queueDeletion(pushkey: last.pushkey, appID: last.appID)
        }
        registration.remember()
        await drainPendingPushDeletions(using: chat, keeping: activeTarget)
    }

    private func drainPendingPushDeletions(using chat: any ChatService, keeping active: PushRegistration.Target? = nil) async {
        for target in PushRegistration.pendingDeletions() {
            guard chat === self.chat, session != nil, !isSigningOut else { return }
            if target == active {
                PushRegistration.removePendingDeletion(pushkey: target.pushkey, appID: target.appID)
                continue
            }
            do {
                try await chat.unregisterPush(pushkey: target.pushkey, appID: target.appID)
                PushRegistration.removePendingDeletion(pushkey: target.pushkey, appID: target.appID)
            } catch {
                // 留在待删清单里，下次对账再补删。
            }
        }
    }

    /// 退出、令牌失效、注销的第一步，要在停聊天、删库之前：换掉推送记号（通知扩展正在解的那条交付前会再核一次，
    /// 认不出就只显示“新消息”），清掉通知和角标（#188）。
    private func invalidateNotifications() {
        PushSession.clear()
        PushNotifications.shared.clearAll()
        #if os(iOS)
        // 分享菜单存进来、还没发的也不留给下一个账号。
        SharedItems.shared.signOut()
        #endif
        IncomingContactLinks.shared.clear()
        SensitiveMedia.shared.clear()
        lastBadge = nil
    }

    /// 限时删服务器上的推送注册（`unregister`，令牌还能用时）。离线删不掉不挡退出。
    private func dropPush(unregister: Bool) async {
        registeredPush = nil
        var targets = PushRegistration.pendingDeletions()
        if let last = PushRegistration.last() {
            let current = PushRegistration.Target(pushkey: last.pushkey, appID: last.appID)
            if !targets.contains(current) { targets.append(current) }
        }
        PushRegistration.forget()
        PushRegistration.clearPendingDeletions()
        let toDelete = targets
        guard unregister, let chat, !toDelete.isEmpty else { return }
        await Self.wait(atMost: .seconds(5)) {
            for target in toDelete {
                try? await chat.unregisterPush(pushkey: target.pushkey, appID: target.appID)
            }
        }
    }

    /// 已读、置顶、静音：先在列表里生效，再告诉服务器；没成就退回去、把错误抛给界面说。
    /// 同一个聊天的几次改动按先后一个个发：连着点开再点关，前一次回话晚到也盖不掉后一次。
    /// 只用在做错了也没关系、能退回去的操作上；拉黑、退群、踢设备这类要等服务器确认，不先假装成功。
    func changeRoom(
        _ roomID: String, _ change: @escaping (inout RoomSummary) -> Void,
        send: @escaping @MainActor (any ChatService) async throws -> Void
    ) async throws {
        guard let chat else { throw ChatServiceError.unavailable }
        let id = UUID()
        roomChanges.append((id, roomID, change))
        applyRoomChanges()
        updateBadge()
        defer {
            roomChanges.removeAll { $0.id == id }
            applyRoomChanges()
            updateBadge()
        }
        let previous = roomSends[roomID]
        let sending = Task {
            _ = await previous?.result
            // 排队时退出登录了：不发了。
            guard self.roomChanges.contains(where: { $0.id == id }) else { return }
            try await send(chat)
        }
        roomSends[roomID] = sending
        defer { if roomSends[roomID] == sending { roomSends[roomID] = nil } }
        try await sending.value
        // 成了：记进列表本身，不等服务推新的一份（晚几毫秒到，中间会闪回旧样子）。期间退出登录了就不记。
        if roomChanges.contains(where: { $0.id == id }), let index = listedRooms.firstIndex(where: { $0.id == roomID }) {
            change(&listedRooms[index])
        }
    }

    /// 服务推来的列表，加上还没等到服务器回话的几处改动，就是界面看到的。
    private func applyRoomChanges() {
        var shown = listedRooms
        for change in roomChanges {
            if let index = shown.firstIndex(where: { $0.id == change.roomID }) { change.apply(&shown[index]) }
        }
        rooms = shown
    }

    /// 角标跟聊天列表的未读走：在这台设备或别的设备上读了，推送不一定会来改角标。
    private func updateBadge() {
        guard roomsSettled else { return }
        // 静音了的聊天不算进角标（服务器那边也不推送它）。
        let total = rooms.reduce(0) { $0 + ($1.membership == .joined && !$1.isMuted ? $1.unreadCount : 0) }
        guard total != lastBadge else { return }
        lastBadge = total
        PushNotifications.shared.setBadge(total)
    }

    #if os(macOS)
    /// 首次同步连上后等首轮列表批次落入基线，再武装本地通知规划器（避免冷启动把历史未读全弹出来）。
    private func scheduleArmMacNotifications(for service: any ChatService) {
        guard !localNotifications.isArmed, armNotificationsTask == nil else { return }
        armNotificationsTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard let self, !Task.isCancelled, self.chat === service, !self.isSigningOut else { return }
            self.localNotifications.arm()
            self.armNotificationsTask = nil
        }
    }

    /// 按同步到的聊天列表变化投递新消息 / 新邀请的本地通知，并清掉已读或已离开房间的旧通知。
    private func handleMacNotifications(for rooms: [RoomSummary]) {
        // 正在退出：推送记号已经清了，再投递会把它重新建出来，旧账号的内容也会留在通知中心（#188）。
        guard !isSigningOut else { return }
        let hideDetails = AppLock.shared.isEnabled || AppLock.shared.isLocked
        let plan = localNotifications.process(rooms: rooms, hideDetails: hideDetails)
        for roomID in plan.clearRoomIDs {
            PushNotifications.shared.removeDelivered(roomID: roomID)
        }
        for item in plan.post {
            PushNotifications.shared.postLocal(item)
        }
    }
    #endif

    /// 等 `work` 做完，最多等 `limit`；超时了它在后台接着做，这里不等了。
    private static func wait(atMost limit: Duration, _ work: @escaping @Sendable () async -> Void) async {
        let once = Once()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            Task {
                await work()
                if once.claim() { continuation.resume() }
            }
            Task {
                try? await Task.sleep(for: limit)
                if once.claim() { continuation.resume() }
            }
        }
    }

    // MARK: 扫码登录电脑

    /// 问一下服务器支不支持扫码登录电脑（进“我”页、打开“+”菜单前），失败就先不显示入口，下次再问。
    func refreshQRLoginSupport() async {
        guard session != nil else { return }
        supportsQRLogin = await matrix.supportsQRLogin()
    }

    // MARK: 服务器管理

    /// 聊天服务给的全部会话（含管理房间），挑管理房间用。
    private var allRooms: [RoomSummary] = []
    /// 服务推来的聊天列表原样（界面看的 `rooms` 是它加上 `roomChanges`）。
    @ObservationIgnored private var listedRooms: [RoomSummary] = []
    /// 已经在界面上生效、还在等服务器的改动，按先后（见 `changeRoom`）。
    @ObservationIgnored private var roomChanges: [(id: UUID, roomID: String, apply: (inout RoomSummary) -> Void)] = []
    /// 每个聊天最后排上的那次发送，后面的等它发完。
    @ObservationIgnored private var roomSends: [String: Task<Void, any Error>] = [:]

    private func updateServerConsole() {
        guard let id = verifiedConsoleID else {
            serverConsole = nil
            return
        }
        // 列表里暂时没有这个会话（退到后台放开 SDK 后列表分批重新加载，管理房间可能在后面几批）：
        // 留着上次的，不让“服务器管理”一会有一会没有。列表里明确不是已加入了才收起。
        if let room = allRooms.first(where: { $0.id == id }) {
            serverConsole = room.membership == .joined ? room : nil
        }
    }

    /// 问服务器：管理房间是哪个、自己是不是管理员。两样都确认了才显示“服务器管理”。
    /// 问不到（断网）的 30 秒内不再问，下次列表变化或回到前台再问。
    func checkServerConsole() async {
        guard let chat, !isCheckingConsole else { return }
        if let last = consoleCheckedAt, ContinuousClock.now - last < Self.consoleCooldown {
            // 冷却期内跳过的不能就这么丢了：期满补问一次（Codex 审查）。
            scheduleConsoleRetry(after: Self.consoleCooldown - (ContinuousClock.now - last))
            return
        }
        isCheckingConsole = true
        defer { isCheckingConsole = false }
        consoleCheckedAt = .now
        let generation = sessionGeneration
        let roomID = await chat.serverConsoleRoomID()
        // nil：问不到（断网、刚回到前台网络还没好），不是“不是管理员”。
        let isAdmin: Bool? = roomID == nil ? nil : try? await matrix.isServerAdmin()
        guard sessionGeneration == generation, self.chat === chat else { return }
        // 只按服务器明确的回答改：确认了是管理员就记下；服务器说不是才收起。问不到的留着上次确认的结果，
        // 不然一次网络抖动就把已经确认过的“服务器管理”藏掉。离开了管理房间由列表里的成员状态收起。
        if let roomID, let isAdmin {
            verifiedConsoleID = isAdmin ? roomID : nil
        }
        updateServerConsole()
        // 有像管理房间的却没确认成（多半是断网），过一会儿再问；真不是管理员的，冷却期满问一次就不再排。
        if verifiedConsoleID == nil, roomID == nil || isAdmin == nil,
           allRooms.contains(where: { $0.isServerConsole && $0.membership == .joined }) {
            scheduleConsoleRetry(after: Self.consoleCooldown)
        }
    }

    private static let consoleCooldown = Duration.seconds(30)

    private func scheduleConsoleRetry(after delay: Duration) {
        guard consoleRetry == nil else { return }
        consoleRetry = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.consoleRetry = nil
            await self?.checkServerConsole()
        }
    }

    func registrationTokens() async throws -> [RegistrationToken] {
        try await adminCall { try await self.matrix.registrationTokens() }
    }

    func issueRegistrationToken(_ kind: InviteKind) async throws -> RegistrationToken {
        try await adminCall { try await self.matrix.issueRegistrationToken(kind) }
    }

    func revokeRegistrationToken(_ token: String) async throws {
        try await adminCall { try await self.matrix.revokeRegistrationToken(token) }
    }

    func registrationPolicy() async throws -> RegistrationPolicy {
        try await adminCall { try await self.matrix.registrationPolicy() }
    }

    func setInviteRequired(_ required: Bool) async throws -> RegistrationPolicy {
        try await adminCall { try await self.matrix.setInviteRequired(required) }
    }

    func adminUserStatus(_ userID: String) async throws -> AdminUserStatus? {
        try await adminCall { try await self.matrix.adminUserStatus(userID) }
    }

    func setUserLocked(_ userID: String, locked: Bool) async throws {
        try await adminCall { try await self.matrix.setUserLocked(userID, locked: locked) }
    }

    func deactivateUser(_ userID: String) async throws {
        try await adminCall { try await self.matrix.deactivateUser(userID) }
    }

    func reportedEvent(roomID: String, eventID: String) async throws -> ReportedEvent? {
        try await adminCall { try await self.matrix.reportedEvent(roomID: roomID, eventID: eventID) }
    }

    func resetUserPassword(_ userID: String, newPassword: String, logoutDevices: Bool) async throws {
        try await adminCall { try await self.matrix.resetUserPassword(userID, newPassword: newPassword, logoutDevices: logoutDevices) }
    }

    /// 令牌被作废了顺手核对一次登录状态（同 devices()）。
    private func adminCall<T>(_ call: () async throws -> T) async throws -> T {
        do {
            return try await call()
        } catch let error as MatrixAccountError where error == .invalidToken || error == .softLoggedOut {
            Task { await validateSession() }
            throw error
        }
    }

    // MARK: 已登录的设备

    /// 这个账号登录着的所有设备，本机在最前。令牌被服务器作废了就顺手核对一次登录状态（退回登录页或输密码）。
    func devices() async throws -> [AccountDevice] {
        do {
            return AccountDevice.sorted(try await matrix.devices(), current: session?.deviceID)
        } catch let error as MatrixAccountError where error == .invalidToken || error == .softLoggedOut {
            Task { await validateSession() }
            throw error
        }
    }

    /// 改一台已登录设备的名字（本机或其他设备）。
    func renameDevice(_ deviceID: String, to name: String) async throws {
        do {
            try await matrix.renameDevice(deviceID, to: name)
        } catch let error as MatrixAccountError where error == .invalidToken || error == .softLoggedOut {
            Task { await validateSession() }
            throw error
        }
    }

    /// 让另一台设备退出。要密码时抛 `DeviceRemovalError.needsPassword`，带上密码再调一次。
    func removeDevice(_ deviceID: String, password: String? = nil) async throws {
        do {
            try await matrix.removeDevice(deviceID, password: password)
        } catch let error as MatrixAccountError where error == .invalidToken || error == .softLoggedOut {
            Task { await validateSession() }
            throw error
        }
    }

    func changePassword(current: String, new: String, signOutOtherDevices: Bool) async throws {
        do {
            try await matrix.changePassword(current: current, new: new, signOutOtherDevices: signOutOtherDevices)
        } catch let error as MatrixAccountError where error == .invalidToken || error == .softLoggedOut {
            Task { await validateSession() }
            throw error
        }
    }

    /// 服务器不收密码时，到账号管理网页上移除设备的地址。
    func deviceRemovalURL(_ deviceID: String) async -> URL? {
        await chat?.deviceRemovalURL(deviceID)
    }

    func accountDeactivationURL() async -> URL? {
        await chat?.accountDeactivationURL()
    }

    /// 手机扫到电脑上的二维码：开始给电脑授权。
    func grantQRLogin(_ qrCode: Data) async throws -> any QRGrant {
        guard let chat, !needsPassword, !isSigningOut else { throw QRLoginError(String(localized: "还没连上服务器，稍后再试")) }
        return try await chat.grantQRLogin(qrCode)
    }

    // MARK: 设备验证

    /// nil：没查成（断网、还没连上），不等于没有。
    func canVerifyWithOtherDevice() async -> Bool? {
        await chat?.canVerifyWithOtherDevice()
    }

    /// 请自己的另一台设备来验证这台。
    func startVerification() async {
        guard let chat, verification == nil || verification?.isOver == true else { return }
        incomingVerification = nil
        verificationTarget = .ownDevice
        verificationIsIncoming = false
        verification = .waitingForOtherDevice
        verificationRound += 1
        let round = verificationRound
        do {
            try await chat.requestVerification()
            // 发请求的时候用户关掉了页面（之后也没开新的一轮）：那时 SDK 手上还没有这次请求，取消不掉，
            // 现在补上，免得另一台设备白弹。
            if closedVerificationRound == round, verificationRound == round + 1, verification == nil {
                await chat.cancelVerification()
            }
        } catch {
            // 只认这一轮：上一轮晚到的失败不能把新的一轮标成失败（#70）。
            guard self.chat === chat, verificationRound == round, verification == .waitingForOtherDevice else { return }
            verification = .failed(Self.message(error))
        }
    }

    /// 向好友发起身份验证（比对 7 个表情）。
    func startUserVerification(userID: String, name: String) async {
        guard let chat, verification == nil || verification?.isOver == true else { return }
        incomingVerification = nil
        // 自己主动去验证这个人：之前拒过也不再挡他的请求。
        verificationDeclines.forget(userID)
        verificationTarget = .peer(userID: userID, name: name)
        verificationIsIncoming = false
        verification = .waitingForOtherDevice
        verificationRound += 1
        let round = verificationRound
        do {
            try await chat.requestUserVerification(userID: userID)
            if closedVerificationRound == round, verificationRound == round + 1, verification == nil {
                await chat.cancelVerification()
            }
        } catch {
            guard self.chat === chat, verificationRound == round, verification == .waitingForOtherDevice else { return }
            verification = .failed(Self.message(error))
        }
    }

    /// 另一台设备或好友的请求：接受。状态当场改（弹窗的收起回调晚一拍才到，看到已经答过就不再当成拒绝）。
    func acceptIncomingVerification() {
        guard let chat, let request = incomingVerification else { return }
        incomingVerification = nil
        verificationDeclines.forget(request.senderID)
        if request.isOwnDevice {
            verificationTarget = .ownDevice
        } else {
            let fallback = handle(request.senderID)
            verificationTarget = .peer(userID: request.senderID, name: request.senderName ?? fallback)
        }
        verificationIsIncoming = true
        verification = .preparing
        verificationRound += 1
        let round = verificationRound
        Task {
            do {
                try await chat.acceptVerification(request)
            } catch {
                guard self.chat === chat, verificationRound == round, verification == .preparing else { return }
                verification = .failed(Self.message(error))
            }
        }
    }

    /// 另一台设备的请求：不是本人的，拒绝（对方马上知道）。
    func declineIncomingVerification() {
        guard let chat, let request = incomingVerification else { return }
        incomingVerification = nil
        if !request.isOwnDevice { verificationDeclines.recordDecline(of: request.senderID) }
        Task { await chat.declineVerification(request) }
    }

    /// 比对表情：一样就确认，不一样就停下。
    func answerVerification(matches: Bool) async {
        guard let chat, case .comparing(let codes) = verification else { return }
        verification = .confirming
        let round = verificationRound
        do {
            try await chat.confirmVerification(matches: matches)
            guard self.chat === chat, verificationRound == round else { return }
            if !matches { verification = .failed(mismatchText(codes)) }
        } catch {
            guard self.chat === chat, verificationRound == round else { return }
            verification = .failed(Self.message(error))
        }
    }

    /// 关掉验证页：还在进行就告诉对方取消，免得它干等到超时。
    func closeVerification() {
        guard let step = verification else { return }
        verification = nil
        closedVerificationRound = verificationRound
        verificationRound += 1
        if !step.isOver, let chat { Task { await chat.cancelVerification() } }
    }

    /// 不知道比的是什么（对方说不一样）时只说“显示的”。整句写出来，不拼词：英文语序不一样。
    private func mismatchText(_ codes: VerificationCodes? = nil) -> String {
        switch (verificationTarget, codes) {
        case (.ownDevice, .some(.emojis)):
            String(localized: "两边的表情不一样，已停止验证。可能有人冒充，先别信任那台设备。")
        case (.ownDevice, .some(.decimals)):
            String(localized: "两边的数字不一样，已停止验证。可能有人冒充，先别信任那台设备。")
        case (.ownDevice, nil):
            String(localized: "两边显示的不一样，已停止验证。可能有人冒充，先别信任那台设备。")
        case (.peer(_, let name), .some(.emojis)):
            String(localized: "两边的表情不一样，已停止验证。可能有人冒充 \(name)，先别轻信。")
        case (.peer(_, let name), .some(.decimals)):
            String(localized: "两边的数字不一样，已停止验证。可能有人冒充 \(name)，先别轻信。")
        case (.peer(_, let name), nil):
            String(localized: "两边显示的不一样，已停止验证。可能有人冒充 \(name)，先别轻信。")
        }
    }

    private func handle(_ event: VerificationEvent) {
        switch event {
        case .request(let request):
            // 正在验证时不接新的（两边同时发起之类）；还有一个没回答的请求时也不接，
            // 不然后来的会盖掉弹窗里的那个（SDK 一次只跟一个，后来的那台等超时就好）。
            // 这一步要在下面的“直接拒掉”之前：拒绝走的是同一个验证控制器，正在进行的那一轮会被它打断（Codex 审查）。
            guard verification == nil || verification?.isOver == true,
                  incomingVerification == nil || incomingVerification?.flowID == request.flowID else { return }
            // 刚拒过的人又来：不弹，直接拒掉（对方马上知道），冷却翻倍不在这里加，只算用户亲手拒的。
            if verificationDeclines.shouldSuppress(request) {
                if let chat { Task { await chat.declineVerification(request) } }
                return
            }
            incomingVerification = request
        case .accepted, .started:
            if verification == .waitingForOtherDevice { verification = .preparing }
        case .codes(let codes):
            guard verification != nil, verification?.isOver == false else { return }
            verification = .comparing(codes)
        case .finished:
            guard verification != nil else { return }
            verification = .done
        case .cancelled(let reason):
            // 还没回答，对方就撤回了请求：弹窗收起。
            if verification == nil || verification?.isOver == true {
                incomingVerification = nil
                return
            }
            switch reason {
            case .acceptedElsewhere, .byUs:
                verification = nil
            case .timedOut:
                switch verificationTarget {
                case .ownDevice:
                    verification = .failed(String(localized: "超时了，另一台设备没有回应。再试一次"))
                case .peer(_, let name):
                    verification = .failed(String(localized: "超时了，\(name) 没有回应。再试一次"))
                }
            case .mismatch:
                verification = .failed(mismatchText())
            case .other:
                switch verificationTarget {
                case .ownDevice:
                    verification = .failed(String(localized: "另一台设备取消了验证"))
                case .peer(_, let name):
                    verification = .failed(String(localized: "\(name) 取消了验证"))
                }
            }
        case .failed:
            guard verification != nil, verification?.isOver == false else { return }
            verification = .failed(String(localized: "验证没成功，再试一次"))
        }
    }

    private static func message(_ error: any Error) -> String {
        if case ChatServiceError.failed(let message) = error { return message }
        return String(localized: "没成功，稍后再试")
    }

    /// 改姓名：先记下来、界面马上显示新的，再传服务器；没传成就等下次连上（回到前台、重新同步）再传。
    func rename(_ name: String) async {
        setPendingName(name)
        await pushPendingName()
    }

    /// 把记下的姓名传上去。失败了留着，界面显示一行蓝字，点了或下次连上时再试。
    func pushPendingName() async {
        guard let chat, pushingNameFor !== chat else { return }
        pushingNameFor = chat
        defer { if pushingNameFor === chat { pushingNameFor = nil } }
        // 传的过程中用户又改了一次：传完这次接着传新的，直到传完最新的那个。
        while let name = pendingName {
            do {
                try await chat.setDisplayName(name)
                // 等的时候退出了（或换了账号）：这次的结果不算数。
                guard self.chat === chat else { return }
                if pendingName == name { setPendingName(nil) }
                nameSyncFailed = false
            } catch {
                guard self.chat === chat else { return }
                // 传的过程中用户又改了：接着试新的（这次失败的那个已经不要了）。
                if pendingName != name { continue }
                nameSyncFailed = true
                return
            }
        }
    }

    private func setPendingName(_ name: String?) {
        pendingName = name
        if name == nil { nameSyncFailed = false }
        guard let session else { return }
        UserDefaults.standard.set(name, forKey: Self.pendingNameKey(session))
    }

    private static func pendingNameKey(_ session: SessionInfo) -> String {
        "pendingDisplayName.\(session.userID)"
    }

    /// 聊天列表滑到快底了：要下一页。
    func loadMoreRooms() {
        guard let chat else { return }
        Task { await chat.loadMoreRooms() }
    }

    /// 退到后台时停止同步，回到前台再开始。
    /// 最后一个窗口退到后台：停同步，等正在发的发完，放开 SDK 和数据库（见 ChatService.suspend）。
    /// iPhone 上向系统要一段后台时间做完这些（最多等 20 秒发送，系统一般给 30 秒）。
    func pauseChat() async {
        #if os(iOS)
        // 正在通话：信令还要靠同步收，打完再停（`callEnded`）。
        guard !CallCenter.shared.isBusy else { return }
        let background = BackgroundTime(name: "Beam.suspendChat")
        defer { background.end() }
        #endif
        await chat?.suspend()
    }

    #if os(iOS)
    /// 通话打完了：人已经不在 App 里，补停同步。
    func callEnded() async {
        if !hasActiveScene { await pauseChat() }
    }
    #endif

    private static func makeChatService(_ credentials: MatrixCredentials, _ vault: CredentialVault?) -> any ChatService {
        MatrixChatService(credentials: credentials, vault: vault)
    }

    /// 不再接收这个聊天服务推来的东西（换服务或退出时）。
    private func cancelSubscriptions() {
        #if os(iOS)
        CallCenter.shared.stop()
        #endif
        roomsTask?.cancel()
        roomsTask = nil
        profileTask?.cancel()
        profileTask = nil
        recoveryTask?.cancel()
        recoveryTask = nil
        authTask?.cancel()
        authTask = nil
        syncTask?.cancel()
        syncTask = nil
        syncStatus = nil
        verificationStatusTask?.cancel()
        verificationStatusTask = nil
        verificationEventsTask?.cancel()
        verificationEventsTask = nil
        #if os(macOS)
        armNotificationsTask?.cancel()
        armNotificationsTask = nil
        localNotifications.reset()
        #endif
        deviceVerification = .unknown
        incomingVerification = nil
        verificationDeclines = VerificationDeclines()
        verification = nil
    }

    /// 退出登录、令牌失效时：停同步、删掉本机的聊天数据库。
    /// 删掉待删名单里的本机聊天库，删干净一个销一个。
    private static func removeAbandonedStores() {
        for folder in AbandonedStores.pending() where MatrixStore.removeAbandoned(folder: folder) {
            AbandonedStores.removed(folder)
        }
    }

    private func tearDownChat() async {
        cancelSubscriptions()
        // 只在真退出、账号作废时清；软退出重输密码还接着用。
        drafts = [:]
        accountLocked = false
        lockCheckFailed = 0
        AvatarCache.clear()
        ThumbnailCache.clear()
        storeUnencrypted = false
        roomsSettled = false
        needsPassword = false
        recovery = .unknown
        passkeyState = PasskeyService.isSupported ? .checking : .unsupported
        unsavedRecoveryKey = nil
        unsavedRecoveryKeyID = nil
        isResettingIdentity = false
        presentsRecoverySetup = false
        passkeyCleanupTask?.cancel()
        passkeyCleanupTask = nil
        if let session { UserDefaults.standard.removeObject(forKey: Self.recoverySetupKey(session)) }
        if let session { UserDefaults.standard.removeObject(forKey: Self.pendingNameKey(session)) }
        pendingName = nil
        nameSyncFailed = false
        profile = OwnProfile()
        supportsQRLogin = false
        let chat = self.chat
        self.chat = nil
        rooms = []
        listedRooms = []
        roomChanges = []
        roomSends = [:]
        allRooms = []
        serverConsole = nil
        verifiedConsoleID = nil
        consoleCheckedAt = nil
        consoleRetry?.cancel()
        consoleRetry = nil
        chatProblem = nil
        await chat?.wipe()
        // 退出时凭据层把这个账号的库记成了待删：上面删干净了就销账，没删干净（或聊天服务根本没起来）
        // 这里再删一次，还不行就留着，下次启动接着删（Codex 优化审查）。
        Self.removeAbandonedStores()
        OutgoingFiles.sweep()
        Self.cleanLegacyRecoveryKeyExports()
    }

    /// 启动、回到前台时在后台核对令牌。服务器明确说失效才退回登录页；连不上就保持登录，下次再验。
    /// 返回这次核对的结果；没核对（已经在核对、正在退出）或结果作废时是 nil。
    @discardableResult
    func validateSession() async -> SessionValidation? {
        if let validation { return await validation.value }
        guard session != nil, !isSigningOut else { return nil }
        let task = Task { await self.performValidation() }
        validation = task
        let result = await task.value
        if validation == task { validation = nil }
        return result
    }

    private func performValidation() async -> SessionValidation? {
        guard let checking = session, !isSigningOut else { return nil }
        let generation = sessionGeneration
        let result = await matrix.validate()
        // 核对期间换了账号或重新输入密码换了令牌（SessionInfo 不变，看 sessionGeneration）：结果作废。
        guard session == checking, sessionGeneration == generation else { return nil }
        switch result {
        case .invalid:
            await expireSession(notice: String(localized: "登录已失效，请重新登录"))
        case .softLoggedOut:
            await enterSoftLogout()
        case .locked:
            await enterLocked()
        case .valid:
            if appleLinked == nil { Task { await refreshAppleLink() } }
        case .unreachable, .signedOut:
            break
        }
        return result
    }

    /// 账号被锁：和软退出一样停掉聊天服务、放开数据库（不删），等解锁。锁着时 SDK 同步也会报
    /// 软退出，不能让它弹“输入密码”：输了密码服务器照样不让登录。
    private func enterLocked() async {
        guard session != nil, !accountLocked, !isSigningOut else { return }
        // 先进了软退出（并发核对时可能）：换成被锁，“输入密码”那层收起来。
        needsPassword = false
        accountLocked = true
        cancelSubscriptions()
        chatProblem = nil
        isResettingIdentity = false
        await chat?.close()
    }

    /// “账号被锁定”页的“再检查一次”：服务器认这个令牌了（管理员解锁了）就用原来的库重建聊天服务。
    func recheckLockedAccount() async {
        guard accountLocked, session != nil, !isSigningOut else { return }
        let generation = sessionGeneration
        let result = await matrix.validate()
        guard accountLocked, session != nil, sessionGeneration == generation else { return }
        switch result {
        case .valid:
            accountLocked = false
            chat = nil
            sessionGeneration += 1
            await startChat()
        case .softLoggedOut:
            // 解锁时管理员顺手让设备退出了：走正常的“输入密码继续”。
            accountLocked = false
            needsPassword = true
        case .invalid:
            accountLocked = false
            await expireSession(notice: String(localized: "登录已失效，请重新登录"))
        case .locked, .unreachable, .signedOut:
            lockCheckFailed += 1
        }
    }

    /// 令牌确定不能用了：清掉本机凭据和聊天数据，回到登录页，顶部说一句为什么。
    /// 和 `signOut()` 一样先挂上 `isSigningOut`、停同步（#65）：吊销令牌在弱网下要等很久，
    /// 期间回到前台、再次失效或用户点退出都不能和正在清理的会话撞上。
    private func expireSession(notice: String) async {
        guard session != nil, !isSigningOut else { return }
        isSigningOut = true
        invalidateNotifications()
        await chat?.stop()
        // 令牌已经不能用了，删不了服务器上的推送注册；Sygnal 推来的旧推送认不出记号，只显示“新消息”。
        await dropPush(unregister: false)
        await matrix.signOut()
        await tearDownChat()
        isSigningOut = false
        session = nil
        signInNotice = notice
        PushNotifications.shared.sweepStale()
    }

    /// SDK 说令牌不认了。软退出直接让用户输密码；说彻底失效的，先问服务器确认（确认失效才清本机数据），
    /// 问不到也按软退出处理：输了密码还能接着用，不会因为一次误判丢掉聊天记录。
    private func handleAuthError(isSoft: Bool, from service: any ChatService) async {
        guard chat === service else { return }
        // 扫码登录的会话：SDK 换不来新令牌才会走到这里，而且不能用密码接着用（扫码每次都是新设备），
        // 只能清掉重新扫码。
        if session?.usesOAuth == true {
            await expireSession(notice: String(localized: "登录已失效，请重新扫码登录"))
            return
        }
        // 软退出也先问一次：被管理员锁定时服务器回的也是 soft_logout，但输密码没用，要换成“账号被锁定”。
        let result = await validateSession()
        guard session != nil, chat === service, !accountLocked else { return }
        // 服务器说这个令牌好好的：SDK 那次多半是一时的（服务器重启、反代抖了一下）。以前照样弹“输入密码”，
        // 令牌明明能用还要用户输密码（#118）。重建聊天服务接着用；10 分钟内又来一次就不再重建，免得来回重启，
        // 按软退出处理。
        if result == .valid, lastAuthRebuild.map({ Date.now.timeIntervalSince($0) > 600 }) ?? true {
            lastAuthRebuild = .now
            // 另起一个任务：这里跑在 authTask 里，cancelSubscriptions 会把它取消，后面建服务的 await 会被打断。
            Task { [weak self] in await self?.rebuildChat(after: service) }
            return
        }
        await enterSoftLogout()
    }

    /// 关掉报错的那个聊天服务，用同一份凭据和库重建一个（不删数据）。
    private func rebuildChat(after service: any ChatService) async {
        guard session != nil, chat === service, !needsPassword, !isSigningOut, !accountLocked else { return }
        cancelSubscriptions()
        await service.close()
        guard session != nil, chat === service, !needsPassword, !isSigningOut, !accountLocked else { return }
        chat = nil
        sessionGeneration += 1
        // Mac 上关窗、最小化、隐藏后也要接着同步收通知，只有系统休眠才等醒来再建（`macDidWake`，#184）。
        guard shouldSync else { return }
        await startChat()
    }

    /// 上次因为 SDK 报令牌失效、服务器却说没事而重建聊天服务的时间（见 `handleAuthError`）。
    @ObservationIgnored private var lastAuthRebuild: Date?

    /// 软退出：停掉聊天服务、放开数据库（不删），主界面上盖一层“输入密码继续”。
    private func enterSoftLogout() async {
        guard session != nil, !needsPassword, !isSigningOut else { return }
        needsPassword = true
        cancelSubscriptions()
        chatProblem = nil
        // 重置加密身份做到一半被踢出：重新输密码后是新的聊天服务，那次重置已经没了（#65）。
        isResettingIdentity = false
        // 服务留着（已关）：用户选“退出这个账号”时还要用它删库。
        await chat?.close()
    }

    /// 软退出后重新输入密码：同一台设备换新令牌，用原来的库和数据库密钥重建聊天服务。
    func reauthenticate(password: String) async throws {
        try await reauthenticate { try await self.matrix.reauthenticate(password: password) }
    }

    func reauthenticateWithApple() async throws {
        let identity = try await confirmWithApple()
        try await reauthenticate { try await self.matrix.reauthenticate(apple: identity) }
    }

    private func reauthenticate(_ login: () async throws -> SessionInfo) async throws {
        // 另一个窗口正在退出：不重新登录，也不动旧的聊天服务（退出要用它删库）。
        guard needsPassword, !isSigningOut else { return }
        let info = try await login()
        guard needsPassword, session != nil, !isSigningOut else { return }
        chat = nil
        session = info
        needsPassword = false
        sessionGeneration += 1
        await startChat()
    }

    private var hasActiveScene: Bool { !activeScenes.isEmpty }

    /// 当前是否应该保持同步：iPhone 只有有前台窗口才同步；Mac 只要系统未休眠就保持同步（最小化、隐藏、关掉所有窗口仍收本地通知）。
    private var shouldSync: Bool {
        #if os(iOS)
        hasActiveScene
        #else
        !isSystemSleeping
        #endif
    }

    /// 前台窗口数从 0 变 1：核对令牌、开始同步。
    func sceneBecameActive(_ id: UUID) async {
        let wasIdle = activeScenes.isEmpty
        activeScenes.insert(id)
        guard wasIdle else { return }
        // 上次刷新的令牌没存进钥匙串：趁回到前台再存一次。
        matrix.vault?.retryPendingSave()
        await validateSession()
        // 核对期间又退到后台（iOS）或系统进入休眠（Mac）：不开同步。
        guard shouldSync else { return }
        // 在系统设置里改过通知权限：变了就经 onChange 注册或删掉推送。
        if PushNotifications.isSupported { await PushNotifications.shared.refreshAuthorization() }
        // 后台延迟送达的旧推送可能把系统角标改旧了，回到前台按当前未读总数重新写一次（Codex 审查）。
        lastBadge = nil
        updateBadge()
        await startChat()
        // 之前断网没确认成管理房间的，回到前台再问（Codex 审查：不然“服务器管理”可能一直不出来）。
        if verifiedConsoleID == nil, allRooms.contains(where: { $0.isServerConsole && $0.membership == .joined }) {
            Task { await checkServerConsole() }
        }
    }

    #if os(macOS)
    /// Mac 回到前台活跃：刷新系统通知权限、核对令牌、重刷 Dock 角标，确保同步在跑。
    func macDidBecomeActive() async {
        matrix.vault?.retryPendingSave()
        await validateSession()
        guard shouldSync else { return }
        if PushNotifications.isSupported { await PushNotifications.shared.refreshAuthorization() }
        lastBadge = nil
        updateBadge()
        await startChat()
        if verifiedConsoleID == nil, allRooms.contains(where: { $0.isServerConsole && $0.membership == .joined }) {
            Task { await checkServerConsole() }
        }
    }

    /// Mac 进入系统休眠：停同步（不放开 Client、不重置本地通知基线，醒来后直接续同步）。
    func macWillSleep() async {
        isSystemSleeping = true
        await chat?.stop()
    }

    /// Mac 从休眠醒来：恢复同步、核对令牌、补传挂起姓名。休眠期间别人发且未读的消息会照常弹本地通知。
    func macDidWake() async {
        isSystemSleeping = false
        matrix.vault?.retryPendingSave()
        await validateSession()
        guard shouldSync else { return }
        if PushNotifications.isSupported { await PushNotifications.shared.refreshAuthorization() }
        await startChat()
        await pushPendingName()
    }

    /// Mac 退出 App：停止同步。
    func macWillTerminate() {
        isSystemSleeping = true
        if let chat {
            Task { await chat.stop() }
        }
    }
    #endif

    /// 钥匙串上次读不出来：再读一次。
    func retryRestore() async {
        guard restoreProblem == .keychainUnreadable, session == nil else { return }
        let restored: SessionInfo?
        do {
            restored = try await matrix.retryRestore()
        } catch RestoreProblem.keychainUnreadable {
            restoreRetryFailed += 1
            return
        } catch {
            // 读出来的是作废的旧凭据：已经清掉了，去登录页重新登录。
            restoreProblem = nil
            signInNotice = String(localized: "上次换的登录凭据没存好，为了账号安全请重新登录")
            return
        }
        // 钥匙串好了但里面本来就没有：去正常登录。
        guard let restored else {
            restoreProblem = nil
            return
        }
        restoreProblem = nil
        pendingName = UserDefaults.standard.string(forKey: Self.pendingNameKey(restored))
        session = restored
        await startChat()
    }

    /// 用户明确放弃读不出来的那份：清掉，去登录。
    func discardUnreadableCredentials() async {
        let discarded = await matrix.discardUnreadableCredentials()
        // 读不出来的那份连库目录名也读不出来（扫码登录的是随机名字），以前就一直留在本机，解密过的附件也在里面（#118）。
        // 这时没有账号在用、聊天服务也没起来，本机的聊天库只可能是它的：全记成待删再删，没删干净的下次启动接着删。
        if discarded, session == nil, chat == nil {
            for folder in MatrixStore.allFolders() { AbandonedStores.record(folder) }
            Self.removeAbandonedStores()
        }
        restoreProblem = nil
    }

    /// 窗口退到后台或关掉：登记离开；返回是不是已经没有窗口在前台了（多窗口时关一个不锁另一个）。
    @discardableResult
    func markSceneInactive(_ id: UUID) -> Bool {
        activeScenes.remove(id) != nil && activeScenes.isEmpty
    }

    /// 最后一个前台窗口退到后台（或关掉）：停同步。
    func sceneWentAway(_ id: UUID) async {
        guard markSceneInactive(id) else { return }
        await pauseChat()
    }

    /// `chat` 是发起这次操作的聊天服务：等的时候退出或换了账号，就不把旧账号的密钥留在内存里。
    func showRecoveryKey(_ key: String, from chat: any ChatService, keyID: String? = nil) {
        guard self.chat === chat, !isSigningOut else { return }
        unsavedRecoveryKey = key
        unsavedRecoveryKeyID = keyID
    }

    func recoveryKeySaved() {
        unsavedRecoveryKey = nil
        unsavedRecoveryKeyID = nil
        if let session { UserDefaults.standard.removeObject(forKey: Self.recoverySetupKey(session)) }
    }

    /// 开启或重置底层 4S 密钥，明文仅暂存在内存里，绝不展示，供立即用通行密钥封存。
    func changeRecovery(_ action: (any ChatService) async throws -> String) async throws {
        guard let chat else { return }
        guard !isSigningOut else { throw ChatServiceError.failed(String(localized: "正在退出登录，没有操作")) }
        guard !isChangingRecovery else { throw ChatServiceError.failed(String(localized: "正在处理，请稍等")) }
        isChangingRecovery = true
        defer { isChangingRecovery = false }
        let generation = sessionGeneration
        let key = try await action(chat)
        let keyID = try? await matrix.defaultSecretStorageKeyID()
        showRecoveryKey(key, from: chat, keyID: keyID)
        // 换了新 4S 密钥后清掉服务器上对应旧密钥的通行密钥记录（docs/M4.md）。
        passkeyCleanupTask?.cancel()
        passkeyCleanupTask = Task { [weak self] in
            await self?.clearStalePasskeyRecords(generation: generation)
        }
    }

    // MARK: 通行密钥找回

    /// 清除早期版本遗留在临时目录里的恢复密码导出文件。
    private static func cleanLegacyRecoveryKeyExports() {
        let folder = FileManager.default.temporaryDirectory.appending(path: "RecoveryKeyExport", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: folder)
    }

    /// 查询服务器上的通行密钥记录（不限制本机是否支持通行密钥，供退出风险检查与界面共用）。
    private func passkeyStoreAvailability() async -> PasskeyRecoveryAvailability {
        guard session != nil, !isSigningOut else { return .none }
        let generation = sessionGeneration
        await passkeyCleanupTask?.value
        guard sessionGeneration == generation, session != nil, !isSigningOut else { return .none }
        do {
            guard let store = try await passkeyCall({ try await self.matrix.passkeyRecoveryStore() }),
                  !store.records.isEmpty
            else {
                return .none
            }
            // 默认 4S 密钥 ID 读不到或为空时不能放行所有同版本记录，按查不到处理（Codex 审查）。
            guard let currentKeyID = try await passkeyCall({ try await self.matrix.defaultSecretStorageKeyID() }),
                  !currentKeyID.isEmpty
            else {
                return .unreachable
            }
            let matching = store.matching(keyID: currentKeyID)
            if !matching.isEmpty { return .available(matching) }
            if store.records.contains(where: { $0.version == PasskeyRecovery.version }) {
                return .outdated
            }
            return .newerVersion
        } catch {
            return .unreachable
        }
    }

    /// 直接问服务器有没有可用的通行密钥找回记录（不读 SDK 本地缓存，新设备还没同步），并同步到 `passkeyState`。
    func passkeyRecoveryAvailability() async -> PasskeyRecoveryAvailability {
        guard PasskeyService.isSupported else {
            passkeyState = .unsupported
            return .unsupported
        }
        let result = await passkeyStoreAvailability()
        passkeyState = result
        return result
    }

    /// 后台刷新通行密钥状态，供“隐私和安全”与聊天列表顶部提醒展示。
    func refreshPasskeyStatus() async {
        _ = await passkeyRecoveryAvailability()
    }

    /// 每次跨 await 后确认还是原来那个账号和会话，防止中途换号把旧账号的记录写进新账号（Codex 审查）。
    private func ensureSamePasskeySession(_ session: SessionInfo, generation: Int, chat: any ChatService) throws {
        guard self.session == session, sessionGeneration == generation, self.chat === chat, !isSigningOut else {
            throw ChatServiceError.unavailable
        }
    }

    /// 用通行密钥加密保存内存里的 4S 密钥，写前先现读服务器记录再合并（最多 5 条）。
    /// 存之前和弹完系统通行密钥之后都会核对 4S 默认密钥 ID，防止另一台设备中途换新导致把旧密钥标成新 ID（Codex 审查）。
    @discardableResult
    func saveRecoveryKeyWithPasskey(
        _ recoveryKey: String,
        expectedKeyID explicitExpectedKeyID: String? = nil,
        verifiedAgainstServer: Bool = false
    ) async throws -> Int {
        guard PasskeyService.isSupported else { throw PasskeyServiceError.unavailable }
        guard let chat, let session, !isSigningOut else { throw ChatServiceError.unavailable }
        let generation = sessionGeneration
        await passkeyCleanupTask?.value
        try ensureSamePasskeySession(session, generation: generation, chat: chat)
        let expectedKeyID = explicitExpectedKeyID ?? ((recoveryKey == unsavedRecoveryKey) ? unsavedRecoveryKeyID : nil)
        if !verifiedAgainstServer && expectedKeyID == nil {
            try await chat.recover(with: recoveryKey)
            try ensureSamePasskeySession(session, generation: generation, chat: chat)
        }
        guard let keyID = try await passkeyCall({ try await self.matrix.defaultSecretStorageKeyID() }),
              !keyID.isEmpty
        else {
            throw PasskeyRecoveryError.missingSecretStorageKey
        }
        try ensureSamePasskeySession(session, generation: generation, chat: chat)
        if let expectedKeyID, keyID != expectedKeyID {
            throw PasskeyRecoveryError.recoveryKeyRotated
        }
        let salt = try PasskeyRecovery.randomBytes()
        let (credentialID, prfKey) = try await PasskeyService.shared.createAndDerive(
            userID: session.userID.description,
            salt: salt
        )
        try ensureSamePasskeySession(session, generation: generation, chat: chat)
        let latestKeyID = try await passkeyCall { try await self.matrix.defaultSecretStorageKeyID() }
        try ensureSamePasskeySession(session, generation: generation, chat: chat)
        guard latestKeyID == keyID else {
            throw PasskeyRecoveryError.recoveryKeyRotated
        }
        let record = try PasskeyRecovery.seal(
            recoveryKey: recoveryKey,
            prfKey: prfKey,
            salt: salt,
            userID: session.userID.description,
            credentialID: credentialID,
            secretStorageKeyID: keyID
        )
        let stored = try await PasskeyRecoverySync.add(
            record,
            currentKeyID: { try await self.passkeyCall { try await self.matrix.defaultSecretStorageKeyID() } },
            load: { try await self.passkeyCall { try await self.matrix.passkeyRecoveryStore() } },
            save: { store in
                try self.ensureSamePasskeySession(session, generation: generation, chat: chat)
                try await self.passkeyCall { try await self.matrix.savePasskeyRecoveryStore(store) }
            })
        passkeyState = .available(stored.matching(keyID: keyID))
        return stored.records.count
    }

    /// 一键开启通行密钥保护：若还没建 4S 密钥先建（已开启但没通行密钥则轮换 4S 密钥，保留现有聊天记录），
    /// 再立刻用通行密钥封存并丢弃内存明文。
    func enablePasskeyProtection() async throws {
        guard PasskeyService.isSupported else { throw PasskeyServiceError.unavailable }
        if unsavedRecoveryKey == nil {
            let needsReset = recovery == .enabled
            try await changeRecovery { chat in
                needsReset ? try await chat.resetRecoveryKey() : try await chat.enableRecovery()
            }
        }
        try await saveUnsavedWithPasskey()
    }

    /// 把内存里刚开启 / 刚重置好的 4S 密钥用通行密钥封存，成功后立即清空内存明文。
    func saveUnsavedWithPasskey() async throws {
        guard let key = unsavedRecoveryKey else { throw ChatServiceError.unavailable }
        try await saveRecoveryKeyWithPasskey(key)
        recoveryKeySaved()
    }

    /// 重置通行密钥：轮换 4S 密钥（保留现有备份里的聊天记录）并立刻用新通行密钥封存。
    func resetPasskeyProtection() async throws {
        guard PasskeyService.isSupported else { throw PasskeyServiceError.unavailable }
        try await changeRecovery { try await $0.resetRecoveryKey() }
        try await saveUnsavedWithPasskey()
    }

    /// 再添一把通行密钥的第 1 步：用已保存的通行密钥在内存中解出 4S 明文并绑定当时的密钥 ID / 会话代次，交由第 2 步核对后封存。
    func unlockForAddingPasskey(records: [PasskeyRecoveryRecord]) async throws -> UnlockedPasskeyRecovery {
        guard PasskeyService.isSupported else { throw PasskeyServiceError.unavailable }
        guard let chat, let session, !isSigningOut else { throw ChatServiceError.unavailable }
        let generation = sessionGeneration
        let (credentialID, prfKey) = try await PasskeyService.shared.assertAndDerive(records: records)
        guard let record = records.first(where: { $0.credentialID == credentialID }) else {
            throw PasskeyServiceError.noMatchingCredential
        }
        try ensureSamePasskeySession(session, generation: generation, chat: chat)
        guard let latestKeyID = try await passkeyCall({ try await self.matrix.defaultSecretStorageKeyID() }),
              !latestKeyID.isEmpty
        else {
            throw PasskeyRecoveryError.missingSecretStorageKey
        }
        try ensureSamePasskeySession(session, generation: generation, chat: chat)
        let key = try PasskeyRecovery.open(
            record: record,
            prfKey: prfKey,
            userID: session.userID.description,
            expectedSecretStorageKeyID: latestKeyID
        )
        // 用 SDK 核对一次，确认这把密钥与当前备份匹配。
        try await chat.recover(with: key)
        try ensureSamePasskeySession(session, generation: generation, chat: chat)
        return UnlockedPasskeyRecovery(
            recoveryKey: key,
            secretStorageKeyID: latestKeyID,
            userID: session.userID.description,
            sessionGeneration: generation
        )
    }

    /// 再添一把通行密钥的第 2 步：核对还是同一账号、同一会话且 4S 密钥 ID 未被其他设备轮换后再封存写回（Codex 审查）。
    @discardableResult
    func saveAdditionalPasskey(_ unlocked: UnlockedPasskeyRecovery) async throws -> Int {
        guard PasskeyService.isSupported else { throw PasskeyServiceError.unavailable }
        guard let session, !isSigningOut,
              sessionGeneration == unlocked.sessionGeneration,
              session.userID.description == unlocked.userID
        else {
            throw ChatServiceError.unavailable
        }
        return try await saveRecoveryKeyWithPasskey(
            unlocked.recoveryKey,
            expectedKeyID: unlocked.secretStorageKeyID,
            verifiedAgainstServer: true
        )
    }

    /// 用通行密钥解开账号数据里的密钥，交给 SDK 找回以前的消息。
    func recoverWithPasskey(records: [PasskeyRecoveryRecord]) async throws {
        guard PasskeyService.isSupported else { throw PasskeyServiceError.unavailable }
        guard let chat, let session, !isSigningOut else { throw ChatServiceError.unavailable }
        let generation = sessionGeneration
        let (credentialID, prfKey) = try await PasskeyService.shared.assertAndDerive(records: records)
        guard let record = records.first(where: { $0.credentialID == credentialID }) else {
            throw PasskeyServiceError.noMatchingCredential
        }
        try ensureSamePasskeySession(session, generation: generation, chat: chat)
        let latestKeyID = try await passkeyCall { try await self.matrix.defaultSecretStorageKeyID() }
        try ensureSamePasskeySession(session, generation: generation, chat: chat)
        let recoveryKey = try PasskeyRecovery.open(
            record: record,
            prfKey: prfKey,
            userID: session.userID.description,
            expectedSecretStorageKeyID: latestKeyID
        )
        try await chat.recover(with: recoveryKey)
        await refreshPasskeyStatus()
    }

    /// 移除服务器上保存的所有通行密钥找回记录。
    func removePasskeyRecoveryRecords() async throws {
        guard session != nil, !isSigningOut else { throw ChatServiceError.unavailable }
        let generation = sessionGeneration
        await passkeyCleanupTask?.value
        guard sessionGeneration == generation, session != nil, !isSigningOut else {
            throw ChatServiceError.unavailable
        }
        try await passkeyCall { try await self.matrix.savePasskeyRecoveryStore(PasskeyRecoveryStore(records: [])) }
        passkeyState = PasskeyService.isSupported ? .none : .unsupported
    }

    private func clearStalePasskeyRecords(generation: Int) async {
        guard sessionGeneration == generation, session != nil, !isSigningOut else { return }
        try? await PasskeyRecoverySync.removeStale(
            currentKeyID: { try await self.matrix.defaultSecretStorageKeyID() },
            load: { try await self.matrix.passkeyRecoveryStore() },
            save: { store in
                guard self.sessionGeneration == generation, self.session != nil, !self.isSigningOut, !Task.isCancelled else { return }
                try await self.matrix.savePasskeyRecoveryStore(store)
            })
    }

    private func passkeyCall<T>(_ call: () async throws -> T) async throws -> T {
        do {
            return try await call()
        } catch let error as MatrixAccountError where error == .invalidToken || error == .softLoggedOut {
            Task { await validateSession() }
            throw error
        }
    }

    /// 忘了恢复密码：开始重置加密身份，返回要怎么确认是本人。
    func startIdentityReset() async throws -> IdentityResetAuth {
        guard let chat else { throw ChatServiceError.unavailable }
        guard !isChangingRecovery, !isResettingIdentity else { throw ChatServiceError.failed(String(localized: "正在处理，请稍等")) }
        isResettingIdentity = true
        do {
            return try await chat.startIdentityReset()
        } catch {
            isResettingIdentity = false
            throw error
        }
    }

    /// 确认后重置加密身份：支持通行密钥时顺便开启新 4S 备份并留在内存待通行密钥封存；
    /// 不支持通行密钥的平台（免签包 / Mac）只重置身份、不生成无法保存的待存密钥，避免卡死（Codex 审查）。
    func finishIdentityReset(password: String?) async throws {
        guard let chat else { return }
        guard !isSigningOut else { throw ChatServiceError.failed(String(localized: "正在退出登录，没有操作")) }
        guard !isChangingRecovery else { throw ChatServiceError.failed(String(localized: "正在处理，请稍等")) }
        isChangingRecovery = true
        defer { isChangingRecovery = false }
        let generation = sessionGeneration
        let enableRecovery = PasskeyService.isSupported
        if let key = try await chat.finishIdentityReset(password: password, enableRecovery: enableRecovery) {
            let keyID = try? await matrix.defaultSecretStorageKeyID()
            showRecoveryKey(key, from: chat, keyID: keyID)
            passkeyCleanupTask?.cancel()
            passkeyCleanupTask = Task { [weak self] in
                await self?.clearStalePasskeyRecords(generation: generation)
            }
        }
        isResettingIdentity = false
    }

    func cancelIdentityReset() async {
        await chat?.cancelIdentityReset()
        isResettingIdentity = false
    }

    func recoverySetupPresented() {
        presentsRecoverySetup = false
    }

    func dismissRecoverySetup() {
        presentsRecoverySetup = false
        if let session { UserDefaults.standard.removeObject(forKey: Self.recoverySetupKey(session)) }
    }

    /// 新账号注册后引导用通行密钥保护聊天记录：不再静默开启 4S，等用户点“开启通行密钥”时一气呵成。
    private func continueRecoverySetup() async {
        if recovery == .enabled || recovery == .needsRecoveryKey {
            await refreshPasskeyStatus()
        }
        guard let session, chat != nil, !needsPassword, unsavedRecoveryKey == nil, !isChangingRecovery,
              UserDefaults.standard.bool(forKey: Self.recoverySetupKey(session)) else { return }
        guard PasskeyService.isSupported else {
            UserDefaults.standard.removeObject(forKey: Self.recoverySetupKey(session))
            return
        }
        switch recovery {
        case .unknown:
            return
        case .needsRecoveryKey:
            UserDefaults.standard.removeObject(forKey: Self.recoverySetupKey(session))
        case .disabled:
            presentsRecoverySetup = true
        case .enabled:
            switch passkeyState {
            case .available, .newerVersion:
                UserDefaults.standard.removeObject(forKey: Self.recoverySetupKey(session))
            case .none, .outdated:
                presentsRecoverySetup = true
            case .checking, .unreachable, .unsupported:
                return
            }
        }
    }

    private static func recoverySetupKey(_ session: SessionInfo) -> String {
        "needsRecoverySetup.\(session.userID)"
    }

    /// 退出前看会不会丢聊天记录（没保存通行密钥、钥匙还没传完、最后一台设备），界面据此决定要不要红字提醒。
    func signOutRisk() async -> SignOutRisk {
        if unsavedRecoveryKey != nil || isChangingRecovery { return .unsavedRecoveryKey }
        guard let chat, session != nil, !isSigningOut else { return .unknown }
        let generation = sessionGeneration
        let uploaded = await chat.finishBackupUpload(timeout: .seconds(15))
        if unsavedRecoveryKey != nil || isChangingRecovery { return .unsavedRecoveryKey }
        guard sessionGeneration == generation, session != nil, !isSigningOut else { return .unknown }
        if !uploaded { return .backupNotUploaded }
        let risk = await chat.signOutRisk()
        if unsavedRecoveryKey != nil || isChangingRecovery { return .unsavedRecoveryKey }
        guard sessionGeneration == generation, session != nil, !isSigningOut else { return .unknown }
        guard risk == .none else { return risk }
        // 去掉恢复密码显示后，通行密钥是唯一恢复载体：即使 SDK 开了 4S，服务器上没有匹配通行密钥也按未开启提醒；
        // 遇到未知新版本记录或读不到当前 4S ID 时按不确定提醒，不误放行（Codex 审查）。
        let availability = await passkeyStoreAvailability()
        if unsavedRecoveryKey != nil || isChangingRecovery { return .unsavedRecoveryKey }
        guard sessionGeneration == generation, session != nil, !isSigningOut else { return .unknown }
        switch availability {
        case .available:
            return .none
        case .none, .outdated:
            return .noRecovery
        case .newerVersion, .checking, .unreachable, .unsupported:
            return .unknown
        }
    }

    /// 先等还没传完的钥匙传上去（最多 15 秒），再让服务器作废令牌、清钥匙串；服务器连不上也照样退出，
    /// 登录页提醒去别的设备把这台删掉。
    func signOut() async {
        // 正在换恢复密码（可能在另一个窗口、另一页）：服务器换好后旧的就作废了，这时退出会把还没交给用户的
        // 新恢复密码一起丢掉。等它换完（界面上退出按钮这时是禁用的）。#69
        guard session != nil, !isSigningOut, !isChangingRecovery else { return }
        isSigningOut = true
        invalidateNotifications()
        await chat?.stop()
        await dropPush(unregister: true)
        let removed = await matrix.signOut()
        await tearDownChat()
        isSigningOut = false
        signInNotice = removed ? nil : String(localized: "已退出。没能通知服务器移除这台设备，可以在其他设备的“已登录的设备”里删掉它")
        session = nil
        PushNotifications.shared.sweepStale()
    }

    /// 注销账号（上架要求 App 内能注销，#49）：服务器停用账号、作废所有设备，再删掉本机的聊天数据，回到登录页。
    /// 等服务器期间挂着 `isSigningOut`：令牌作废后 SDK 报的失效不会被当成软退出或另起一次清理。
    /// 失败（密码不对、断网、唯一管理员）时什么都不动，照常用。
    func deactivateAccount(password: String) async throws {
        try await deactivateAccount {
            try await self.matrix.deactivate(password: password)
            return String(localized: "账号已注销")
        }
    }

    func deactivateAccountWithApple() async throws {
        guard session != nil, !isSigningOut, !isChangingRecovery else { return }
        let identity = try await confirmWithApple()
        try await deactivateAccount {
            try await self.matrix.deactivate(apple: identity)
                ? String(localized: "账号已注销")
                : String(localized: "账号已注销。还要在“设置 → 你的名字 → 通过 Apple 登录”里移除 Beam")
        }
    }

    /// `request` 让服务器注销，返回登录页上显示的那句话。
    private func deactivateAccount(_ request: () async throws -> String) async throws {
        guard session != nil, !isSigningOut else { return }
        guard !isChangingRecovery else { throw ChatServiceError.failed(String(localized: "正在保存通行密钥，等它完成再注销")) }
        isSigningOut = true
        let notice: String
        do {
            notice = try await request()
        } catch {
            isSigningOut = false
            throw error
        }
        invalidateNotifications()
        await chat?.stop()
        // 账号停用后服务器不再给它推送，本机忘掉注册记录就行。
        await dropPush(unregister: false)
        await tearDownChat()
        isSigningOut = false
        signInNotice = notice
        session = nil
        PushNotifications.shared.sweepStale()
    }

    func dismissSignInNotice() {
        signInNotice = nil
    }
}

#if os(iOS)
/// 退到后台时向系统要的一段时间；做完或时间到了都结束。
@MainActor
final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            self?.end()
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
#endif

/// 几条路谁先到谁算（见 `AppModel.wait(atMost:_:)`）。
private final class Once: Sendable {
    private let done = Mutex(false)

    func claim() -> Bool {
        done.withLock { done in
            defer { done = true }
            return !done
        }
    }
}
