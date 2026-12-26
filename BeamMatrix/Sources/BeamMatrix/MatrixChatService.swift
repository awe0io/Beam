import BeamCore
import Foundation
import MatrixRustSDK
import Synchronization

/// iOS 上的聊天：拿账号层（`RESTMatrixSession`）的凭据交给 matrix-rust-sdk 恢复登录，
/// 用 SyncService（Simplified Sliding Sync）同步，RoomListService 出聊天列表，Timeline 出会话。
///
/// 每个账号 + 设备一份 SQLite 库（SDK 的库不能多个账号共用），退出登录时删掉。
public actor MatrixChatService: ChatService {
    /// 记“我的设备”会话 ID 的账号数据（只有自己能看到，同一账号的每台设备共用）。
    static let myDevicesEventType = "io.awe0.beam.my_devices"
    /// “我的设备”会话的名字。
    private static let myDevicesName = "我的设备" // l10n: 不翻（房间名存在服务器上，也用来认旧房间）
    /// 屏蔽名单（Matrix 的忽略用户）的账号数据，同一账号的每台设备共用。
    static let blockedUsersEventType = "m.ignored_user_list"

    let credentials: MatrixCredentials
    private let paths: StorePaths
    private let roomsBroadcast = Broadcast<[RoomSummary]>()
    private let profileBroadcast = Broadcast<OwnProfile>()
    private let recoveryBroadcast = Broadcast<RecoveryStatus>()
    private let authBroadcast = Broadcast<Bool>()
    private let syncBroadcast = Broadcast<SyncStatus>()
    /// 这台设备验证了没有、验证过程中的事（见 DeviceVerification.swift）。
    private let verificationBroadcast = Broadcast<DeviceVerification>()
    private let verificationRelay = EventRelay<VerificationEvent>()
    /// 收到的通话信令（见 CallTransport.swift）。
    let callRelay = EventRelay<ReceivedCallSignal>()
    /// SDK 的验证控制器：加密层初始化完就拿着，拿过之后 SDK 才会把收到的验证请求转给我们。
    private var verificationController: SessionVerificationController?
    private var verificationSetupTask: Task<Void, Never>?
    /// 这个账号的本机文件还能不能写：退出登录删目录前关掉，晚到的下载不会把目录重新建出来。
    private let files = AccountFiles()
    /// 消息编号：退到后台重建时间线后同一条消息还是同一个号。
    private let messageIDs = MessageIDs()
    private var verificationDelegate: VerificationDelegate?
    /// 启动或同步失败后下一次重试前等多久，失败一次翻一倍，最多 60 秒，连上后归位。
    private var retryDelay: Duration = .seconds(2)
    /// 收到过令牌失效：不再自动重连（不然会一直拿失效的令牌刷 401），等 AppModel 处理。
    private var authFailed = false
    private var profile = OwnProfile()
    private var avatarURL: String?
    /// 每次处理资料更新加一，用来丢掉被后来的更新赶超的结果。
    private var profileGeneration = 0

    /// 已经读到“我的设备”是哪个会话（没有也算读到了）。之前不开任何发送队列。
    private var myDevicesKnown = false
    /// 正在找 / 建“我的设备”：两个窗口同时第一次打开时等同一个，不各建一个（#118）。
    private var myDevicesLookup: Task<String, Error>?
    /// 最近一次改屏蔽名单，后来的排在它后面。
    private var blockedUsersChange: Task<Void, Error>?
    /// 正在核对“这是私聊”记上了没有，和这次运行里接受过的私聊邀请（会话 → 对方），见 `keepDirect`。
    private var directChange: Task<Void, Never>?
    private var acceptedDirects: [String: String] = [:]
    private var client: Client?
    private var syncService: SyncService?
    /// 推送规则，聊天静音没有只看它；变了（哪台设备上静音、取消静音都算）会叫 `pushRulesChanged`。跟着 `client` 一起建、
    /// 一起放开，一直用同一份：自己刚改的它马上知道。每次重新拿的是存在本机的那份，要等同步带回来才更新：刚静音完
    /// 读到的还是没静音；点错了马上再点一下，第二下以为不用改就没发，服务器停在第一下（都实测过）。
    private var pushRules: NotificationSettings?
    /// 推送规则变过几次：算摘要算到一半变了的，那批算完要把静音重算一遍。
    private var pushRulesVersion = 0
    private var roomListEntries: RoomListEntriesWithDynamicAdaptersResult?
    /// 聊天列表一页多少个、现在要了几页：滑到底再多要一页。
    private static let roomPageSize: UInt32 = 200
    private var roomPages = 1
    private var handles: [TaskHandle] = []
    private var roomUpdatesTask: Task<Void, Never>?
    private var starting: Task<Void, Error>?
    private var roomEntries: [Room] = []
    /// 和 `roomEntries` 下标一一对应的列表摘要（退出了的、读不到的是 nil）：只给新来、被替换的房间重算。
    private var roomRows: [RoomRow?] = []
    /// 已经问过服务器都有谁的会话（见 `requestMissingMembers`），问过一次不再问。
    private var membersRequested: Set<String> = []
    /// 替用户读掉“只有服务器还算着”的未读（见 `clearServerOnlyUnread`）：每个会话正在跑的那次、排在最后的那次，和上次读到哪条。
    private var serverUnreadTasks: [String: Task<Void, Never>] = [:]
    private var lastServerUnreadTask: Task<Void, Never>?
    private var serverUnreadCleared: [String: String] = [:]
    /// 聊天列表清空（退出、拆掉服务）一次加一：清空前还在算的那批摘要作废，不往新列表里套。
    private var roomListGeneration = 0
    private var myDevicesRoomID: String? {
        didSet { if let myDevicesRoomID { rememberMyDevices(myDevicesRoomID) } }
    }
    /// 当过“我的设备”的会话（现在的和以前的），存在本机：账号数据读不到、或者里面混进了别人换了新的以后，
    /// 旧的照样按“只能有自己”核对，离线时排在里面的文件不会因为它变成“普通群”就发出去。
    private var myDevicesHistory: Set<String> = []
    /// 断线、退到后台以后收到过服务器的新数据了没有。没有时本机的成员列表可能是旧的（离线期间有人被拉进来），
    /// 要核对成员的会话一律不放行（见 `MembershipGate.markFresh`）。
    private var syncedSinceReconnect = false
    /// 服务器上一共有几个会话（聊天列表的 loading state 给的）。超过 SDK 一批同步的数量时，
    /// 重连后第一次 running 还没同步到排在后面的会话，核对成员要直接问服务器（#118）。
    private var roomCount: UInt32?
    /// 人数不对的会话：服务一直盯着（会话关了也盯），停掉它们的发送队列。
    let gate: MembershipGate
    /// 现在该不该同步（退到后台、退出登录后是 false），出错后的自动重来看它。
    private var wantsSync = false
    private var retryTask: Task<Void, Never>?
    /// 退出登录后这个服务就作废了，不再启动任何东西。
    private var tornDown = false

    /// 退到后台时放开了 Client（见 `suspend`）：回到前台 `start()` 重建，这期间要打开会话的等着。
    private var suspended = false
    /// 正在放开 Client（等正在发的发完、关数据库）。回到前台的 `start()` 先等它收手。
    private var suspending: Task<Void, Never>?
    /// 发送队列里正在发的本地消息（事务 ID）。退到后台先等它们发完：Client 一 pause 发送就停了。
    private var sending = Set<String>()
    /// 发送被 SDK 停掉、等着再开的会话，和连着没发成几次（见 `resendLater`）。
    private var resendTasks: [String: Task<Void, Never>] = [:]
    private var resendAttempts: [String: Int] = [:]
    /// 打开着的会话：放开 Client 时结束它们的消息流，界面回到前台重新打开。
    private var openChats: [WeakChat] = []
    /// 最近看过的几个会话不关：时间线留在内存里接着收更新，再进去马上就是最新的（消息 ID 不变，撤回也照样生效），
    /// 不用等加密库重新打开。放开 Client、退出登录、拉黑、退群时放手。
    private var warmRooms = RecentlyUsed<MatrixChatRoom>(limit: 5)
    /// 放开 Client 以后、新的聊天列表来之前：界面上留着旧列表，不推空的过去（不然回到前台列表闪一下空）。
    private var awaitingRoomList = false

    /// 凭据的读写口（见 CredentialVault）：扫码登录的会话由 SDK 刷新令牌，新令牌经它写回；
    /// 重建 Client 时也从它取最新的，绝不拿旧的 refresh token 去刷新（服务器会删掉整台设备）。
    private let vault: CredentialVault?

    /// 扫码登录时建好、已经登录的 Client：第一次启动直接用它，不再恢复一次（见 MatrixQRLogin）。
    private var prebuiltClient: Client?

    public init(credentials: MatrixCredentials, vault: CredentialVault? = nil) {
        self.credentials = credentials
        self.vault = vault
        paths = StorePaths(credentials: credentials)
        gate = MembershipGate(heldStore: paths.identityHeldURL)
    }

    init(credentials: MatrixCredentials, vault: CredentialVault?, client: Client) {
        self.credentials = credentials
        self.vault = vault
        paths = StorePaths(credentials: credentials)
        gate = MembershipGate(heldStore: paths.identityHeldURL)
        prebuiltClient = client
    }

    // MARK: 同步

    public func start() async throws {
        guard !tornDown, !authFailed else { throw ChatServiceError.unavailable }
        wantsSync = true
        // 刚退到后台又回来、还在放开 Client：等它收手（它看到 wantsSync 就不放开了；已经 pause 了就放开，下面重建）。
        if let suspending { await suspending.value }
        suspended = false
        if let syncService {
            await syncService.start()
            return
        }
        if let starting { return try await starting.value }
        syncBroadcast.send(.connecting)
        let task = Task { try await self.bootstrap() }
        starting = task
        defer { starting = nil }
        do {
            try await task.value
        } catch {
            // 启动这一步就失败了（刚登录就断网、服务器没响应）：过一会儿自己再试，不用等切到后台再回来。
            if !(error is CancellationError) {
                syncBroadcast.send(.offline)
                scheduleRetry()
            }
            throw error
        }
    }

    public nonisolated func syncStatus() -> AsyncStream<SyncStatus> {
        syncBroadcast.subscribe()
    }

    /// 每次 await 回来先看服务还在不在（等的时候可能已经退出登录），不在就别再挂任何东西。
    private func checkAlive() throws {
        if tornDown || Task.isCancelled { throw CancellationError() }
    }

    /// 半途失败（比如建同步服务时断网）：把已经挂上的全撤掉、放开 Client。
    /// 不然下次重试会对同一个数据库再建一个 Client，旧的订阅也一直挂着。
    private func bootstrap() async throws {
        do {
            try await bootstrapSteps()
        } catch {
            await syncService?.stop()
            for handle in handles { handle.cancel() }
            handles = []
            gate.stopAll()
            roomUpdatesTask?.cancel()
            roomUpdatesTask = nil
            warmRooms.removeAll()
            roomListEntries = nil
            syncService = nil
            pushRules = nil
            client = nil
            throw error
        }
    }

    private func bootstrapSteps() async throws {
        // 上次启动半途失败时 gate 被 stopAll 过：这一轮可以再起身份订阅。
        gate.activate()
        let client: Client
        if let prebuilt = prebuiltClient {
            prebuiltClient = nil
            client = prebuilt
            // 登录成功到凭据存进 vault 之间 SDK 若刷新过令牌，那次写回没处落脚（vault 还是空的）：补写一次，
            // 免得下次启动拿旧的 refresh token 去刷新（服务器会删掉整台设备）。
            if let session = try? client.session() {
                vault?.refreshTokens(
                    userID: session.userId, deviceID: session.deviceId,
                    accessToken: session.accessToken, refreshToken: session.refreshToken, oauthData: session.oauthData)
            }
        } else {
            client = try await buildClient()
        }
        let pushRules = await client.getNotificationSettings()
        try checkAlive()
        // 下载过的附件超过上限的，从最久没用过的删起（后台做，不耽误启动）。
        let downloads = downloadsFolder
        Task.detached(priority: .background) { AttachmentCache.trim(downloads) }
        // 发文件时时间线里的本地回显带上传进度。
        client.enableSendQueueUploadProgress(enable: true)
        self.client = client
        // 重新认一遍：放开 Client 这段时间别的设备可能换了一个，或者往里面拉了人。
        myDevicesRoomID = nil
        self.pushRules = pushRules
        pushRules.setDelegate(delegate: PushRuleChanges { [weak self] in
            Task { await self?.pushRulesChanged() }
        })
        myDevicesHistory = paths.loadMyDevicesHistory()
        // 令牌被服务器作废（软退出或彻底失效）时 SDK 会叫这个。
        if let handle = try? client.setDelegate(delegate: AuthDelegate { [weak self] isSoft in
            Task { await self?.handleAuthError(isSoft: isSoft) }
        }) {
            handles.append(handle)
        }

        // 发送队列先整体关住：上次没发完的消息不能在核对会话成员之前就发出去（“我的设备”、私聊里可能
        // 趁离线多了人）。全局关着时 SDK 也不会重新排上次的消息；连上网后按会话一个个打开（见 refreshSendQueues）。
        await client.enableAllSendQueues(enable: false)
        // 发送队列：订阅错误。
        handles.append(client.subscribeToSendQueueStatus(listener: SendQueueErrors()))
        // 正在发的（退到后台先等它们发完再放开 Client）。
        if let handle = try? await client.subscribeToSendQueueUpdates(listener: SendQueueTracker { [weak self] roomID, update in
            Task { await self?.track(update, in: roomID) }
        }) {
            handles.append(handle)
        }

        // 通话信令：开始同步前就订上。
        handles.append(client.subscribeToCustomToDeviceMessages(
            eventTypes: [CallSignal.eventType], listener: CallSignalListener(relay: callRelay)))

        // 离线模式：断网时 SDK 进 offline 并自己探测网络，回来了自动回到 running。
        // 每个聊天一次最多带几条新消息：SDK 默认只带最新一条，未读数和预览又只按带来的算，所以切到后台再回来，来了五条
        // 只写“1”；最后一条要是表情回应、撤回、改字，前面那条新消息在列表上就完全看不出来（实测）。带 100 条，够到列表的
        // “99+”；只下漏掉的，平常不多花流量。这台设备第一次同步时每个聊天都要带，少带些。
        // 不开 SDK 的“自动往前翻”（enableAutomaticBackPagination）来补：刚登录、还没恢复聊天记录时它会把每个聊天的历史
        // 全翻一遍，找一条解得开的；正在翻的时候切到后台，关数据库要多等 5 秒（都是实测）。
        let syncService = try await client.syncService().withOfflineMode()
            .withRoomListTimelineLimit(limit: client.rooms().isEmpty ? 20 : 100)
            .finish()
        try checkAlive()
        let roomListService = syncService.roomListService()
        let roomList = try await roomListService.allRooms()
        try checkAlive()
        // 聊天列表的同步状态只在收到服务器的数据之后才变（matrix-sdk-ui room_list_service/state.rs）：
        // 断线重连后第一次变成 recovering / running，说明本机的会话状态已经是新的了，这时才核对成员、放行发送。
        handles.append(roomListService.state(listener: RoomListStateListener { [weak self] state in
            Task { await self?.roomListStateChanged(state) }
        }))
        let loading = try roomList.loadingState(listener: RoomListLoadingListener { [weak self] state in
            Task { await self?.roomCountChanged(state) }
        })
        handles.append(loading.stateStream)
        roomCountChanged(loading.state)

        let (updates, continuation) = AsyncStream<[RoomListEntriesUpdate]>.makeStream()
        roomPages = 1
        let entries = roomList.entriesWithDynamicAdapters(
            pageSize: Self.roomPageSize, listener: RoomListListener(continuation: continuation))
        _ = entries.controller().setFilter(kind: .all(filters: [.nonLeft, .nonSpace]))
        roomListEntries = entries
        handles.append(entries.entriesStream())
        roomUpdatesTask = Task { [weak self] in
            for await batch in updates {
                await self?.applyRoomUpdates(batch)
            }
        }

        // 同步状态：连上了就重新打开发送（断网失败后 SDK 会停掉发送队列）；出错或意外停了就过一会儿重来。
        handles.append(syncService.state(listener: SyncStateListener { [weak self] state in
            Task { await self?.syncStateChanged(state) }
        }))
        self.syncService = syncService
        // 验证控制器在开始同步前就去准备：SDK 只在控制器已经存在时才转发收到的验证请求，
        // 等列表、头像都弄完再拿，启动期间别的设备发来的请求就漏了。
        verificationSetupTask?.cancel()
        verificationSetupTask = Task { [weak self] in await self?.prepareVerificationController() }
        if wantsSync { await syncService.start() }
        try checkAlive()

        // 新登录的设备这时本机还没有账号数据，读不到；第一批列表可能已经认出来了（见 recognizeMyDevices），别拿空的盖掉。
        if let id = await loadMyDevicesRoomID(client) { myDevicesRoomID = id }
        // 知道哪个是“我的设备”之后才开发送队列，不然它会被当成普通会话直接打开。
        myDevicesKnown = true
        await refreshSendQueues()
        publishRooms()

        if let handle = try? client.subscribeToOwnProfile(listener: ProfileUpdates { [weak self] profile in
            Task { await self?.apply(profile) }
        }) {
            handles.append(handle)
        }
        await refreshProfile()

        // 聊天恢复密码的状态：先报一次现在的，之后跟着 SDK 推。刚恢复登录时加密层还在后台初始化（这时是 unknown），
        // 等初始化完再报一次，免得一直停在“还不知道”。
        let encryption = client.encryption()
        let recovery = recoveryBroadcast
        recovery.send(Self.status(encryption.recoveryState()))
        handles.append(encryption.recoveryStateListener(listener: RecoveryListener { state in
            recovery.send(Self.status(state))
        }))
        // 这台设备验证了没有，和恢复密码一样：先报现在的，跟着 SDK 推，初始化完再报一次。
        let verification = verificationBroadcast
        verification.send(DeviceVerification(encryption.verificationState()))
        handles.append(encryption.verificationStateListener(listener: VerificationStateUpdates { state in
            verification.send(DeviceVerification(state))
        }))
        Task {
            await encryption.waitForE2eeInitializationTasks()
            recovery.send(Self.status(encryption.recoveryState()))
            verification.send(DeviceVerification(encryption.verificationState()))
        }
    }

    private func buildClient() async throws -> Client {
        try paths.create()
        // 令牌可能被 SDK 刷新过：取 vault 里同一台设备的最新一份。
        let credentials = vault?.current.flatMap {
            $0.userID == self.credentials.userID && $0.deviceID == self.credentials.deviceID ? $0 : nil
        } ?? self.credentials
        let sessionDelegate = vault.map(VaultSessionDelegate.init)
        func builder(_ version: SlidingSyncVersionBuilder) -> ClientBuilder {
            let dataPath = paths.data.path(percentEncoded: false)
            let cachePath = paths.cache.path(percentEncoded: false)
            // 有数据库密钥（新登录的）就加密本机的库；旧版本登录的没有，照旧不加密（见 MatrixCredentials.storeKey）。
            let base = if let key = credentials.storeKey {
                ClientBuilder().sqliteStore(config: SqliteStoreBuilder(dataPath: dataPath, cachePath: cachePath).key(key: key))
            } else {
                ClientBuilder().sessionPaths(dataPath: dataPath, cachePath: cachePath)
            }
            // 扫码登录的会话：SDK 刷新令牌后通过委托写回钥匙串；多进程模式下所有会话都要装（见 beamSession）。
            return base.beamSession(sessionDelegate)
                .homeserverUrl(url: credentials.homeserver.absoluteString)
                .slidingSyncVersionBuilder(versionBuilder: version)
                // 聊天恢复密码要求交叉签名已经建好（SDK 默认不建）：不开的话开启恢复后状态停在 incomplete，
                // 新设备也恢复不了（Gemini 查 matrix-rust-sdk recovery 源码发现的）。
                .autoEnableCrossSigning(autoEnableCrossSigning: true)
        }
        // 第一次要联网问服务器支持哪种 Sliding Sync，记下来；之后断网打开也能用本机的库。
        let client: Client
        if let saved = paths.savedSlidingSyncVersion {
            client = try await builder(saved).build()
            // 记下的版本以后服务器可能不支持了（升级换了接口），一直用它就一直连不上（Gemini 优化审查）。
            // 每次启动在后台再问一次（一次 .well-known + /versions），不支持了就改记服务器现在支持的，下次启动用新的。
            // 问不到（断网）SDK 回空列表，什么都不改。
            let paths = paths
            Task.detached(priority: .utility) { [client] in
                let available = await client.availableSlidingSyncVersions()
                guard !available.isEmpty, !available.contains(client.slidingSyncVersion()) else { return }
                if available.contains(.stable) {
                    paths.saveSlidingSyncVersion(.stable)
                } else if available.contains(.unstable) {
                    paths.saveSlidingSyncVersion(.unstable)
                }
            }
        } else {
            client = try await builder(.discover).build()
            paths.saveSlidingSyncVersion(client.slidingSyncVersion())
        }
        sessionDelegate?.slidingSyncVersion.withLock { $0 = client.slidingSyncVersion() }
        try await client.restoreSession(session: Session(
            accessToken: credentials.accessToken,
            refreshToken: credentials.refreshToken,
            userId: credentials.userID,
            deviceId: credentials.deviceID,
            homeserverUrl: credentials.homeserver.absoluteString,
            oauthData: credentials.oauthData,
            slidingSyncVersion: client.slidingSyncVersion()
        ))
        return client
    }

    private func scheduleRetry() {
        guard wantsSync, !authFailed, !tornDown, retryTask == nil else { return }
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, .seconds(60))
        retryTask = Task {
            try? await Task.sleep(for: delay)
            retryTask = nil
            guard !Task.isCancelled, wantsSync, !authFailed, !tornDown else { return }
            if let syncService {
                await syncService.start()
            } else {
                // 还没启动起来过：整个再启动一次（失败了 start 里会再排下一次）。
                try? await start()
            }
        }
    }

    private func syncStateChanged(_ state: SyncServiceState) async {
        guard !tornDown else { return }
        switch state {
        case .running:
            retryDelay = .seconds(2)
            syncBroadcast.send(.online)
            // 不在这里开发送队列：running 只说明同步开始跑了，还没收到新数据（见 roomListStateChanged）。
        case .offline:
            syncBroadcast.send(.offline)
            markStale()
        case .error:
            syncBroadcast.send(.offline)
            markStale()
            scheduleRetry()
        case .terminated:
            markStale()
            // 我们自己停的（退到后台）不算；想同步却停了就重来。
            if wantsSync { scheduleRetry() }
        case .idle:
            break
        }
    }

    /// 聊天列表下拉：排着的那次退避重试取消掉，间隔从头算，马上再连一次。
    /// 已经在同步的 `SyncService.start()` 什么也不做；离线、出错停下的会重新开始。
    public func reconnect() async {
        guard wantsSync, !authFailed, !tornDown else { return }
        retryTask?.cancel()
        retryTask = nil
        retryDelay = .seconds(2)
        if let syncService {
            await syncService.start()
        } else {
            // 还没启动起来过（刚登录就断网）：整个再启动一次，失败了 start 里会再排下一次。
            try? await start()
        }
    }

    public func stop() async {
        wantsSync = false
        retryTask?.cancel()
        retryTask = nil
        await syncService?.stop()
    }

    // MARK: 推送

    public func registerPush(_ registration: PushRegistration) async throws {
        let client = try await readyClient()
        try await client.setPusher(
            identifiers: PusherIdentifiers(pushkey: registration.pushkey, appId: registration.appID),
            kind: .http(data: HttpPusherData(
                url: Push.gateway, format: .eventIdOnly,
                defaultPayload: Push.defaultPayload(session: registration.session))),
            appDisplayName: "Beam", // l10n: 不翻
            deviceDisplayName: registration.deviceName,
            profileTag: nil,
            lang: registration.language,
            // 这台手机一次只登一个账号：同一台服务器上别的账号用这个 pushkey 的旧注册（以前退出时没删成）一起删掉，
            // 不然换号以后还会收到旧账号的推送。
            append: false
        )
    }

    public func unregisterPush(pushkey: String, appID: String) async throws {
        let client = try await readyClient()
        try await client.deletePusher(identifiers: PusherIdentifiers(pushkey: pushkey, appId: appID))
    }

    public func suspend() async {
        await stop()
        // 库不在共享容器里（免签包、Mac）挂起时不会被杀，照旧留着 Client，回来接着同步。
        guard StoreRoots.shared != nil, !tornDown, suspending == nil else { return }
        let task = Task { await self.releaseClient() }
        suspending = task
        await task.value
        suspending = nil
    }

    /// 等正在发的发完（最多 20 秒，后台一般给 30 秒），pause（关发送队列、等正在写的写完、关掉所有数据库连接
    /// 和文件锁），再整个放开。不用 SDK 的 resume：它会把所有会话的发送队列一起打开，还会重新排上次没发完的，
    /// 绕过“核对完成员和身份再逐个开队列”（docs/M4.md，Codex 审查）。回到前台照冷启动的流程重建。
    private func releaseClient() async {
        if let pending = starting { _ = try? await pending.value }
        let deadline = ContinuousClock.now + .seconds(20)
        while !sending.isEmpty, !wantsSync, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(300))
        }
        // 正在重置加密身份（等用户输密码、去浏览器批准，或正在交给服务器）：这次重置跟着 Client，
        // 放开就作废了，界面上开着的密码框、浏览器里批准的都对不上（Codex 审查）。去浏览器批准本身就要切出去，
        // 重新开始也只会再切出去一次。这种时候只停同步、不放开（很少见，同 Mac 和免签包的做法）。
        // 身份已经换好、只差开恢复密码的那一步（handle 是 nil）不依赖 Client，照常放开。
        guard !wantsSync, !tornDown, !identityResetBusy, identityReset?.handle == nil, let client else { return }
        // 跟着旧 Client 在下的附件作废（SDK 的下载没有取消口，只能不要结果）：界面安静地回到没下载，再点重新下（#185）。
        files.gate.invalidate()
        try? await client.pause()
        for handle in handles { handle.cancel() }
        handles = []
        gate.stopAll(retainingLimits: true)
        roomUpdatesTask?.cancel()
        roomUpdatesTask = nil
        roomListEntries = nil
        syncService = nil
        pushRules = nil
        self.client = nil
        roomEntries = []
        roomRows = []
        membersRequested = []
        roomListGeneration += 1
        awaitingRoomList = true
        sending = []
        cancelResends()
        cancelServerUnread()
        verificationSetupTask?.cancel()
        verificationSetupTask = nil
        verificationController?.setDelegate(delegate: nil)
        verificationController = nil
        verificationDelegate?.detach()
        verificationDelegate = nil
        // 正在进行的验证（等对方回应、比对表情）跟着控制器作废了：告诉界面结束这一轮、可以重新开始，
        // 不然界面停在比对那一步，确认发给新的控制器对不上，也开不了新的一轮（Codex 审查）。
        // 还没回答的验证请求也收起来。没有在验证时界面不理这两个事件。
        verificationRelay.send(.failed)
        verificationRelay.send(.cancelled(.byUs))
        for chat in openChats { chat.value?.detach() }
        openChats = []
        warmRooms.removeAll()
        suspended = true
    }

    /// 发送队列的变化：记下正在发的；一时没发出去的过一会儿接着发。
    private func track(_ update: RoomSendQueueUpdate, in roomID: String) {
        switch update {
        case .newLocalEvent(let id), .retryEvent(let id):
            sending.insert(id)
        case .cancelledLocalEvent(let id):
            sending.remove(id)
        case .sentEvent(let id, _):
            sending.remove(id)
            resendAttempts[roomID] = nil
        case .sendError(let id, _, let isRecoverable):
            sending.remove(id)
            if isRecoverable { resendLater(in: roomID) }
        default:
            break
        }
    }

    /// 断网、服务器一时出错：SDK 试三次（一两秒）不行就把这个会话的发送停掉，自己不会再开。断网了有重连后的
    /// `refreshSendQueues` 接着；只有发送抖了一下、同步没断的话谁也不开，那条停在“没发出去”，后面的一直“发送中”
    /// （实测）；表情回应、撤回没发成的，界面上连红色感叹号都没有。隔 2、4、8……60 秒再开，最多 6 次：传到一半断掉的
    /// 大文件每次都要从头传，不没完没了地试。
    private func resendLater(in roomID: String) {
        let attempt = resendAttempts[roomID, default: 0]
        guard syncedSinceReconnect, resendTasks[roomID] == nil, attempt < 6 else { return }
        resendAttempts[roomID] = attempt + 1
        resendTasks[roomID] = Task {
            try? await Task.sleep(for: .seconds(min(60, 2 << attempt)))
            guard !Task.isCancelled else { return }
            resendTasks[roomID] = nil
            guard !tornDown, syncedSinceReconnect, let room = try? client?.getRoom(roomId: roomID) else { return }
            // 人数不对、有人换了身份没确认的照样不开。
            gate.enableIfAllowed(room)
        }
    }

    /// 断线、放开 Client、退出登录：不用自己再开了，重连后 `refreshSendQueues` 一起开。
    private func cancelResends() {
        for task in resendTasks.values { task.cancel() }
        resendTasks = [:]
        resendAttempts = [:]
    }

    /// 打开的会话记下来（弱引用），顺手清掉已经关了的。
    private func remember(_ chat: MatrixChatRoom) {
        openChats.removeAll { $0.value == nil }
        openChats.append(WeakChat(value: chat))
    }

    public nonisolated func authErrors() -> AsyncStream<Bool> {
        authBroadcast.subscribe()
    }

    private func handleAuthError(isSoft: Bool) async {
        guard !authFailed, !tornDown else { return }
        authFailed = true
        wantsSync = false
        retryTask?.cancel()
        retryTask = nil
        await syncService?.stop()
        authBroadcast.send(isSoft)
    }

    public func close() async {
        await shutDown()
    }

    public func wipe() async {
        await shutDown()
        // 先关掉写入（等正在落盘的那一个写完），再删目录：之后下载完的都不再写。
        files.gate.close()
        paths.remove()
    }

    /// 停同步、取消所有订阅、放开 Client（数据库连接随之关掉）。可以重复调。
    private func shutDown() async {
        tornDown = true
        wantsSync = false
        retryTask?.cancel()
        retryTask = nil
        // 还在启动的那次先停下、等它收手，免得删完库它又把同步开起来。
        if let pending = starting {
            pending.cancel()
            _ = try? await pending.value
        }
        await syncService?.stop()
        for handle in handles { handle.cancel() }
        handles = []
        cancelResends()
        cancelServerUnread()
        gate.stopAll()
        // 留着的会话拿着 Client，不放手数据库就关不掉、删不干净。
        warmRooms.removeAll()
        roomUpdatesTask?.cancel()
        roomUpdatesTask = nil
        roomListEntries = nil
        syncService = nil
        pushRules = nil
        client = nil
        roomEntries = []
        roomRows = []
        membersRequested = []
        roomListGeneration += 1
        roomsBroadcast.send([])
        recoveryBroadcast.send(.unknown)
        verificationSetupTask?.cancel()
        verificationSetupTask = nil
        verificationController?.setDelegate(delegate: nil)
        verificationController = nil
        verificationDelegate?.detach()
        verificationDelegate = nil
        verificationBroadcast.send(.unknown)
        // 退出时连正在提交的一起作废（提交那边醒来会 checkAlive 失败，不再开恢复密码）。
        await dropIdentityReset()
    }

    // MARK: 聊天列表

    public nonisolated func rooms() -> AsyncStream<[RoomSummary]> {
        roomsBroadcast.subscribe()
    }

    /// 列表滑到底：已经要的几页都满了（后面可能还有）才多要一页，不满就是全部了。
    public func loadMoreRooms() {
        guard let roomListEntries, roomEntries.count >= roomPages * Int(Self.roomPageSize) else { return }
        roomPages += 1
        roomListEntries.controller().addOnePage()
    }

    /// 只给这批增量带来的房间（新出现的、信息变了被 SDK 换掉的）算摘要，别的沿用。原来每来一批都把所有
    /// 已加载的房间挨个重读一遍（每个两三次 SDK 调用，200 个房间一条消息就是几百次，Codex 优化审查）。
    /// 先算完再一起套到两份列表上，中间不会有半截的状态；等的时候列表被清空了（退出）就整批作废。
    private func applyRoomUpdates(_ batch: [RoomListEntriesUpdate]) async {
        let generation = roomListGeneration
        let rulesVersion = pushRulesVersion
        let userID = credentials.userID
        let diffs = batch.map { ListDiff<Room>($0) }
        let pushRules = pushRules
        var rowDiffs: [ListDiff<RoomRow?>] = []
        for diff in diffs {
            rowDiffs.append(await diff.asyncMap { await Self.rowWithAvatar(of: $0, userID: userID, pushRules: pushRules) })
        }
        guard generation == roomListGeneration else { return }
        roomEntries.apply(diffs)
        roomRows.apply(rowDiffs)
        awaitingRoomList = false
        await recognizeMyDevices()
        publishRooms()
        // 刚打开时常见：本机的列表还在算，第一次同步就带来了在别的设备上改的静音。
        if rulesVersion != pushRulesVersion { await refreshMuted() }
        requestMissingMembers()
        clearServerOnlyUnread()
    }

    /// 表情回应、取消回应、核对身份的步骤都是加密的，服务器分不出来，一律当新消息算。本机不算未读，也就没人去读，
    /// 服务器的数一直留着：读完别的消息，它推来的未读总数（图标角标）还是 1，明明都看过了（实测）。
    /// 所以本机没有未读、服务器还算着的，替用户发一个私有回执读到最后一条，别人看不到。一个个来，不同时开一堆时间线。
    private func clearServerOnlyUnread() {
        for case let row? in roomRows where row.isUnreadOnServerOnly {
            let id = row.summary.id
            guard serverUnreadTasks[id] == nil else { continue }
            let previous = lastServerUnreadTask
            let task = Task {
                await previous?.value
                // 服务器的数先变，本机的晚 10～30 毫秒才算出来（实测）：每条真消息都会这样闪一下，等过去再看。
                try? await Task.sleep(for: .seconds(1))
                let cleared = await clearServerUnread(roomID: id)
                guard !Task.isCancelled else { return }
                serverUnreadTasks[id] = nil
                // 刚才发回执的时候又来了表情：那次更新被上面的 guard 跳过了，再看一眼。
                if cleared { clearServerOnlyUnread() }
            }
            serverUnreadTasks[id] = task
            lastServerUnreadTask = task
        }
    }

    private func clearServerUnread(roomID: String) async -> Bool {
        guard !Task.isCancelled,
              roomRows.contains(where: { $0?.summary.id == roomID && $0?.isUnreadOnServerOnly == true }),
              let room = try? client?.getRoom(roomId: roomID), let timeline = try? await room.timeline(),
              // 同一条不读第二次：读了服务器还不减，再发也没用。
              let last = await timeline.latestEventId(), last != serverUnreadCleared[roomID]
        else { return false }
        // 最后一条可能是刚到的真消息、还没算进未读：再等一会儿核对一遍，回执只发到等之前就有的那条。
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled, let info = try? await room.roomInfo(), info.isUnreadOnServerOnly else { return false }
        do { try await timeline.sendReadReceipt(receiptType: .readPrivate, eventId: last) } catch { return false }
        serverUnreadCleared[roomID] = last
        return true
    }

    private func cancelServerUnread() {
        for task in serverUnreadTasks.values { task.cancel() }
        serverUnreadTasks = [:]
        lastServerUnreadTask = nil
    }

    /// 没起名字、本机又不知道里面都有谁的会话（新登录的设备只同步到最后一条消息）：挨个问服务器要一次成员列表，
    /// 要到了重算那一行的名字。没要到的，等它下次有变化再问。
    private func requestMissingMembers() {
        var rooms: [Room] = []
        for (room, row) in zip(roomEntries, roomRows) where row?.needsMembers == true {
            if membersRequested.insert(room.id()).inserted { rooms.append(room) }
        }
        guard !rooms.isEmpty else { return }
        let generation = roomListGeneration
        Task {
            for room in rooms {
                // 退出、退到后台放开了 Client：剩下的不问了，别攥着它不放。
                guard generation == roomListGeneration else { return }
                if (try? await room.members()) != nil {
                    await refreshSummary(roomID: room.id())
                } else if generation == roomListGeneration {
                    membersRequested.remove(room.id())
                }
            }
        }
    }

    /// 认出“我的设备”是哪个会话，不让它在列表里又当普通聊天列一遍。只在启动时读一次账号数据不够：新登录的设备要等
    /// 第一次同步才有（实测），别的设备后来才建的也是同步过来的。所以没认出来时，列表每来一批都看一眼。
    private func recognizeMyDevices() async {
        guard myDevicesRoomID == nil, let client,
              roomRows.contains(where: { $0?.summary.name == Self.myDevicesName }) else { return }
        var found = await loadMyDevicesRoomID(client)
        // 别的设备刚建好、账号数据晚一步才同步到：先按名字认。
        if found == nil, (try? await client.accountData(eventType: Self.myDevicesEventType)) == nil {
            found = await existingMyDevicesRoom(client)
        }
        if let found, myDevicesRoomID == nil { myDevicesRoomID = found }
    }

    /// 推给界面：“我的设备”不在列表里（它固定在顶上）。只用算好的摘要，不碰 SDK。
    private func publishRooms() {
        if awaitingRoomList, roomRows.isEmpty { return }
        roomsBroadcast.send(roomRows.compactMap { $0?.summary }.filter { $0.id != myDevicesRoomID })
    }

    /// 摘要加上头像：群用群头像；私聊一般不设群头像，用对方的（Element X 也这样）。
    /// 推送规则里没设过就是没静音，不退回 `RoomInfo` 里缓存的那份：取消静音时 SDK 只改内存里的，
    /// 重开 App、从后台回来读到的还是存下来的“静音”，对方再发消息也不变，Mac 上就一直不弹这个聊天的通知（实测）。
    private static func rowWithAvatar(of room: Room, userID: String, pushRules: NotificationSettings?) async -> RoomRow? {
        guard var row = await row(of: room, userID: userID) else { return nil }
        if let avatar = room.avatarUrl() {
            row.summary.avatarURL = avatar
        } else if row.summary.avatarURL == nil, row.summary.isDirect {
            row.summary.avatarURL = await room.heroes().first { $0.userId != userID }?.avatarUrl
        }
        if let pushRules { row.summary.isMuted = await isMuted(roomID: row.summary.id, pushRules: pushRules) }
        return row
    }

    private static func isMuted(roomID: String, pushRules: NotificationSettings) async -> Bool {
        (try? await pushRules.getUserDefinedRoomNotificationMode(roomId: roomID)) == .mute
    }

    /// 在哪台设备上静音、取消静音了：SDK 不会为它重发聊天列表那一行，自己把每一行的静音重算一遍。
    private func pushRulesChanged() async {
        pushRulesVersion += 1
        await refreshMuted()
    }

    private func refreshMuted() async {
        guard let pushRules else { return }
        let generation = roomListGeneration
        var modes: [String: Bool] = [:]
        for id in roomRows.compactMap({ $0?.summary.id }) {
            modes[id] = await Self.isMuted(roomID: id, pushRules: pushRules)
            // 等的时候列表清空了（退出、退到后台）：作废，也别攥着 Client 不放。
            guard generation == roomListGeneration else { return }
        }
        for index in roomRows.indices {
            guard let id = roomRows[index]?.summary.id, let muted = modes[id] else { continue }
            roomRows[index]?.summary.isMuted = muted
        }
        publishRooms()
    }

    /// 置顶、静音、标为已读 / 未读之后马上重算这一个聊天的摘要推给界面：标签、推送规则的变化
    /// 不一定会让 SDK 的聊天列表发增量，等它的话列表要到下一条消息才变。
    private func refreshSummary(roomID: String) async {
        guard let index = roomEntries.firstIndex(where: { $0.id() == roomID }) else { return }
        let generation = roomListGeneration
        let row = await Self.rowWithAvatar(of: roomEntries[index], userID: credentials.userID, pushRules: pushRules)
        // 等的时候列表变了（退出、增量挪了位置）：这次作废，后面的增量会带上新状态。
        guard generation == roomListGeneration, index < roomEntries.count, roomEntries[index].id() == roomID,
              index < roomRows.count else { return }
        roomRows[index] = row
        publishRooms()
    }

    /// 列表里的一行。
    private struct RoomRow: Sendable {
        var summary: RoomSummary
        /// 没起名字、本机又不知道里面都有谁：要问服务器才拼得出名字（见 `requestMissingMembers`）。
        var needsMembers = false
        /// 本机没有未读，服务器还算着（见 `clearServerOnlyUnread`）。
        var isUnreadOnServerOnly = false
    }

    private static func row(of room: Room, userID: String) async -> RoomRow? {
        guard let info = try? await room.roomInfo() else { return nil }
        let membership: RoomSummary.Membership
        switch info.membership {
        case .joined: membership = .joined
        case .invited: membership = .invited
        default: return nil
        }
        var preview: String?
        var lastSenderName: String?
        var lastMessageIsOwn = false
        var lastMessageIsCall = false
        var lastActivity: Date?
        switch await room.latestEvent() {
        case .remote(let timestamp, let sender, let isOwn, let profile, let content):
            if let kind = MessageMapping.kind(of: content) {
                preview = ChatMessage.preview(of: kind)
                lastSenderName = MessageMapping.name(of: sender, profile: profile)
                lastMessageIsOwn = isOwn
                if case .call = kind { lastMessageIsCall = true }
            }
            lastActivity = MessageMapping.date(timestamp)
        case .local(let timestamp, let sender, let profile, let content, _):
            if let kind = MessageMapping.kind(of: content) {
                preview = ChatMessage.preview(of: kind)
                lastSenderName = MessageMapping.name(of: sender, profile: profile)
                lastMessageIsOwn = true
            }
            lastActivity = MessageMapping.date(timestamp)
        case .remoteInvite:
            preview = localized("邀请你聊天")
        case .none:
            break
        }
        let inviter = membership == .invited ? (try? await room.inviter()) : nil
        // 标成私聊但实际不止两个人（别的客户端拉了人进来）：按群聊显示，名字照常显示。
        let isDirect = info.isDirect && info.activeMembersCount <= 2
        let people = membership == .joined && (isDirect || info.isUnnamed)
            ? await ChatPeople(of: room, info: info, me: userID) : nil
        var summary = RoomSummary(
            id: info.id,
            name: title(of: room, info: info, people: people),
            preview: preview,
            lastSenderName: lastSenderName,
            lastMessageIsOwn: lastMessageIsOwn,
            lastActivity: lastActivity,
            unreadCount: Int(info.numUnreadMessages),
            isDirect: isDirect,
            membership: membership,
            isServerConsole: RoomSummary.isServerConsoleAlias(info.canonicalAlias, userID: userID),
            inviterID: inviter?.userId,
            inviterName: inviter?.displayName,
            // 走了的不算：再加他要另开一个聊天，不能认成“已经有了”。
            directUserID: isDirect ? people?.present.first?.id : nil,
            isPinned: info.isFavourite,
            isMuted: info.cachedUserDefinedNotificationMode == .mute,
            isMarkedUnread: info.isMarkedUnread
        )
        if isDirect { summary.avatarURL = people?.peer?.avatarURL }
        summary.lastMessageIsCall = lastMessageIsCall
        return RoomRow(
            summary: summary, needsMembers: people?.isIncomplete ?? false,
            isUnreadOnServerOnly: info.isUnreadOnServerOnly)
    }

    /// 会话显示的名字。没起名字的按里面的人拼，不用 SDK 算的（写死了英文，见 `UnnamedChat`）。
    private static func title(of room: Room, info: RoomInfo, people: ChatPeople?) -> String {
        if info.isUnnamed, let people { return people.title ?? localized("未命名的聊天") }
        return info.displayName ?? room.displayName() ?? localized("未命名的聊天")
    }

    // MARK: 会话

    /// “我的设备”（现在的和以前的）只能有自己（1），私聊最多两个人（2）：超了在会话里警告、不让发。其他会话不限（nil）。
    /// 用 `isDirect()` 不用 `roomInfo()`：已加入的会话它只读本机的 m.direct 记录，不会出错；
    /// `roomInfo()` 出错时以前被当成普通群直接放行。
    func memberLimit(of room: Room) async -> UInt64? {
        let id = room.id()
        if id == myDevicesRoomID || myDevicesHistory.contains(id) { return 1 }
        // 退到后台放开 Client 前盯着的会话照旧按原来的人数盯：别的客户端去掉了私聊标记再拉人进来，
        // 不能因为重建了 Client 就当普通群聊放行（Codex 审查）。
        let retained = gate.retainedLimit(id)
        if await room.isDirect() { return min(2, retained ?? 2) }
        return retained
    }

    private func rememberMyDevices(_ id: String) {
        guard myDevicesHistory.insert(id).inserted else { return }
        paths.saveMyDevicesHistory(myDevicesHistory)
    }

    /// 断线、出错、退到后台：本机的成员列表可能要过时了。要核对的会话先停住，等收到新数据再核对。
    private func markStale() {
        syncedSinceReconnect = false
        cancelResends()
        gate.markStale()
    }

    /// 重连后要等 running 才算“本机的会话状态是新的”：matrix-sdk-ui 的聊天列表（room_list_service/state.rs）
    /// 刚启动和断线后先进 settingUp / recovering，那一轮只同步按最近活动排的前 20 个会话；下一轮切到
    /// 每批 100 个往下长，收到它的回应才进 running。以前 recovering 就核对，排在 20 名以后的私聊
    /// 拿的是断线前的成员缓存（离线期间被拉进来的人看不到），核对通过就放行了发送队列（#118，对照 SDK 源码核实）。
    private func roomListStateChanged(_ state: RoomListServiceState) async {
        guard !tornDown else { return }
        switch state {
        case .running:
            guard !syncedSinceReconnect else { return }
            syncedSinceReconnect = true
            await refreshSendQueues()
        case .settingUp, .recovering:
            break
        case .initial, .error, .terminated:
            markStale()
        }
    }

    private func roomCountChanged(_ state: RoomListLoadingState) {
        if case .loaded(maximumNumberOfRooms: let count) = state { roomCount = count }
    }

    /// running 那一轮同步到了前多少个会话（SDK 的 ALL_ROOMS_DEFAULT_GROWING_BATCH_SIZE）。
    private static let firstGrowingBatch: UInt32 = 100

    /// 收到新数据后打开发送：发送队列从不整体打开（整体打开再把不该发的关回去，中间有空当会发出去）。
    /// 要核对成员的会话交给 `MembershipGate`：重连后一律重新核对，不拿断线前的结果直接放行。
    /// 其他会话直接开（断网失败后 SDK 会把它们停住）。
    private func refreshSendQueues() async {
        guard myDevicesKnown, let client else { return }
        // 这一轮新盯上的会话先不核对：收到新数据时 markFresh 会把所有会话核对一遍，
        // 这里再核一次就是同一个会话启动时问两遍服务器（Gemini 审查第 15 条）。
        var unchecked: [String] = []
        for room in client.rooms() where room.membership() == .joined {
            let pending = await room.prepareSendQueue()
            guard !tornDown, self.client === client else { return }
            // 有上次没发完的消息、又是加密的会话：先订上身份变化、等 SDK 报完当前状态再放（订之前队列停着）。
            // 不然冷启动后不进这个会话，对方离线时换了身份也照样发出去（#118 第二轮：身份订阅以前只在会话窗口里）。
            // 上次记着有人没确认的会话也订：确认了（SDK 报“没问题了”）才放。
            if pending > 0 || gate.isHeld(room.id()), await room.isEncrypted() {
                gate.watchIdentity(room)
            }
            if let limit = await memberLimit(of: room) {
                if gate.watch(room, limit: limit, me: credentials.userID, client: client, checkNow: false) {
                    unchecked.append(room.id())
                }
            } else {
                enableUnwatchedQueue(room)
            }
        }
        // 中途断了（markStale）就不会有 markFresh：先按本机数据核对，给“发送前查”一个结果。
        // 会话多于第一批同步的数量（或者还不知道有多少）：排在后面的还没同步到，这一轮核对直接问服务器。
        let confirmWithServer = roomCount.map { $0 > Self.firstGrowingBatch } ?? true
        if syncedSinceReconnect { gate.markFresh(confirmWithServer: confirmWithServer) } else { gate.check(unchecked) }
    }

    /// 检查打开会话期间 client 有没有被后台放开或换掉；正在放开就等它收手再判断（Codex 审查）。
    private func isCurrentClient(_ client: Client) async throws -> Bool {
        if let suspending { await suspending.value }
        try checkAlive()
        return self.client === client
    }

    public func open(roomID: String) async throws -> any ChatRoom {
        while true {
            let client = try await readyClient()
            guard let room = try? client.getRoom(roomId: roomID) else { throw ChatServiceError.roomNotFound }
            do {
                await room.prepareSendQueue()
                let limit = await memberLimit(of: room)
                guard try await isCurrentClient(client) else { continue }
                let chat: MatrixChatRoom
                if let warm = warmRooms.value(for: roomID), warm.belongs(to: client) {
                    chat = warm
                } else {
                    chat = try await MatrixChatRoom.open(room, client: client, cache: paths.cache, gate: gate, files: files, ids: messageIDs)
                    guard try await isCurrentClient(client) else {
                        chat.detach()
                        continue
                    }
                    remember(chat)
                    warmRooms.insert(chat, for: roomID)
                }
                if let limit {
                    gate.watch(room, limit: limit, me: credentials.userID, client: client)
                } else {
                    // 发送队列整体关着（见 bootstrap）：不用核对成员的会话打开时开它自己的。
                    enableUnwatchedQueue(room)
                }
                return chat
            } catch let error as ChatServiceError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if try await !isCurrentClient(client) { continue }
                throw ChatServiceError.failed(localized("打不开这个聊天，请稍后再试"))
            }
        }
    }

    public func openMedia(roomID: String) async throws -> any ChatRoom {
        while true {
            let client = try await readyClient()
            guard let room = try? client.getRoom(roomId: roomID) else { throw ChatServiceError.roomNotFound }
            do {
                let chat = try await MatrixChatRoom.open(
                    room, client: client, cache: paths.cache, gate: gate, files: files, ids: messageIDs,
                    requiresEncryption: false, mediaOnly: true)
                guard try await isCurrentClient(client) else {
                    chat.detach()
                    continue
                }
                remember(chat)
                return chat
            } catch let error as ChatServiceError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if try await !isCurrentClient(client) { continue }
                throw ChatServiceError.failed(localized("没打开这个聊天的照片和文件，请稍后再试"))
            }
        }
    }

    /// 现在不用核对成员的会话打开发送；以前核对过的（比如私聊标记被别的设备去掉了）还交给 gate，不直接放行（#70）。
    /// 不核对成员的会话也要经 gate：有人换了加密身份还没确认的，队列照样停着（#118）。
    private func enableUnwatchedQueue(_ room: Room) {
        gate.enableIfAllowed(room)
    }

    public func serverConsoleRoomID() async -> String? {
        guard let client = try? await readyClient(),
              let alias = RoomSummary.serverConsoleAlias(userID: credentials.userID),
              let resolved = try? await client.resolveRoomAlias(roomAlias: alias),
              let room = try? client.getRoom(roomId: resolved.roomId),
              let info = try? await room.roomInfo(), info.membership == .joined
        else { return nil }
        return resolved.roomId
    }

    public func openServerConsole(roomID: String) async throws -> any ChatRoom {
        while true {
            let client = try await readyClient()
            // 以服务器解析的别名为准（Codex / Gemini 审查：房间自己写的别名谁都能伪造，伪造的会被当成不加密的管理房间打开）。
            let resolved = await serverConsoleRoomID()
            guard try await isCurrentClient(client) else { continue }
            guard resolved == roomID, let room = try? client.getRoom(roomId: roomID)
            else { throw ChatServiceError.roomNotFound }
            do {
                // 同 open(roomID:)：同步的 enableSendQueue 第一次碰这个会话会起 tokio 任务，不先准备好会闪退（#65）。
                await room.prepareSendQueue()
                guard try await isCurrentClient(client) else { continue }
                let chat = try await MatrixChatRoom.open(
                    room, client: client, cache: paths.cache, gate: gate, files: files, ids: messageIDs, requiresEncryption: false)
                guard try await isCurrentClient(client) else {
                    chat.detach()
                    continue
                }
                remember(chat)
                // 发送队列可能整体关着（#35：核对成员前不发），管理房间不用核对，打开它自己的。
                room.enableSendQueue(enable: true)
                return chat
            } catch let error as ChatServiceError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if try await !isCurrentClient(client) { continue }
                throw ChatServiceError.failed(localized("打不开服务器管理，请稍后再试"))
            }
        }
    }

    public func directChat(with user: MatrixUserID) async throws -> String {
        let client = try await readyClient()
        let userID = user.description
        if userID == credentials.userID { throw ChatServiceError.cannotChatWithSelf }
        // 已有的私聊里挑一个加密、还只有两个人的；被拉进第三个人的不再当私聊用，新建一个。
        // 对方删掉了聊天、拒绝了邀请的只剩自己，发了没人收得到，也新建一个（不在旧的里重新邀请：
        // SDK 的邀请带不上“这是私聊”，对方那边会变成群聊）。
        for room in (try? client.getDmRooms(userId: userID)) ?? [] where room.membership() == .joined {
            guard room.activeMembersCount() <= 2, await room.isEncrypted(),
                  await Self.onlyMembers([credentials.userID, userID], in: room),
                  await Self.onlyMe(in: room, userID: credentials.userID) != true else { continue }
            return room.id()
        }
        // 对方已经邀请过、自己还没接受的：加入它，不另建一个（#65）。`getDmRooms` 只列已加入的，要自己找。
        for room in client.rooms() where room.membership() == .invited {
            guard await room.isDirect(), (try? await room.inviter())?.userId == userID, room.activeMembersCount() <= 2,
                  await room.isEncrypted(), await Self.onlyMembers([credentials.userID, userID], in: room) else { continue }
            guard await join(room, client: client) else { throw ChatServiceError.failed(localized("没能加入和对方的聊天，请稍后再试")) }
            return room.id()
        }
        do {
            _ = try await client.getProfile(userId: userID)
        } catch {
            throw Self.profileLookupError(error)
        }
        do {
            return try await client.createRoom(request: CreateRoomParameters(
                name: nil, isEncrypted: true, isDirect: true,
                visibility: .private, preset: .trustedPrivateChat, invite: [userID]
            ))
        } catch {
            throw ChatServiceError.failed(localized("没能建立聊天，请稍后再试"))
        }
    }

    public func displayName(of user: MatrixUserID) async throws -> String {
        let client = try await readyClient()
        if user.description == credentials.userID { throw ChatServiceError.cannotChatWithSelf }
        do {
            let profile = try await client.getProfile(userId: user.description)
            let name = profile.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return name.isEmpty ? user.localpart : name
        } catch {
            throw Self.profileLookupError(error)
        }
    }

    /// 问对方资料失败时给人看的话：服务器回了 Matrix 错误（没这个人、不让问别的服务器的人）才说找不到；
    /// 断网、超时、回的不是 Matrix 错误（比如反代 502）说连不上，别让人以为用户名写错了（Gemini 优化审查）。
    static func profileLookupError(_ error: any Error) -> ChatServiceError {
        guard case ClientError.MatrixApi(let kind, _, _, _) = error else {
            return .failed(localized("暂时连不上服务器，检查一下网络再试"))
        }
        if case .limitExceeded = kind { return .failed(localized("试得太频繁了，等一会儿再试")) }
        return .userNotFound
    }

    /// 加密、私有（只能被邀请进）；不标成私聊（`isDirect: false`），人数不受私聊“只有两个人”的核对限制。
    public func createGroup(name: String?, members: [MatrixUserID]) async throws -> String {
        let client = try await readyClient()
        let ids = Array(Set(members.map(\.description))).filter { $0 != credentials.userID }.sorted()
        guard !ids.isEmpty else { throw ChatServiceError.failed(localized("至少拉一个人进群")) }
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            return try await client.createRoom(request: CreateRoomParameters(
                name: name?.isEmpty == false ? name : nil, isEncrypted: true, isDirect: false,
                visibility: .private, preset: .privateChat, invite: ids
            ))
        } catch {
            throw ChatServiceError.failed(localized("没能建群，请稍后再试"))
        }
    }

    public func invite(_ users: [MatrixUserID], to roomID: String) async throws {
        let client = try await readyClient()
        guard let room = try? client.getRoom(roomId: roomID) else { throw ChatServiceError.roomNotFound }
        // 私聊、“我的设备”加了人就不再是私密的了，发送核对也会把它们停住：这里直接不让加。
        if await memberLimit(of: room) != nil { throw ChatServiceError.failed(localized("私聊和“我的设备”不能加人，另建一个群聊")) }
        var failed: [String] = []
        for user in users where user.description != credentials.userID {
            do { try await room.inviteUserById(userId: user.description) } catch { failed.append(user.localpart) }
        }
        if !failed.isEmpty {
            let names = failed.joined(separator: localized("、"))
            throw ChatServiceError.failed(localized("\(names) 没邀请成功，请稍后再试"))
        }
    }

    /// 每次都以账号数据为准（同步会把别的设备写的带过来），不只认本机缓存：
    /// 两台设备同时第一次打开、各建了一个时，账号数据最后留下的那个就是大家共用的。
    /// 账号数据还没同步过来但本机已经在一个“我的设备”会话里（别的设备建的）时直接用它。
    public func myDevicesRoom() async throws -> String {
        if let lookup = myDevicesLookup { return try await lookup.value }
        let lookup = Task { try await findOrCreateMyDevicesRoom() }
        myDevicesLookup = lookup
        defer { myDevicesLookup = nil }
        return try await lookup.value
    }

    private func findOrCreateMyDevicesRoom() async throws -> String {
        let client = try await readyClient()
        var found = await loadMyDevicesRoomID(client)
        if found == nil { found = await existingMyDevicesRoom(client) }
        // 本机没有：可能只是第一次同步还没把账号数据带过来。建新的之前直接问服务器（#118），
        // 问不到就不建，免得每台新设备都各建一个。
        if found == nil { found = try await serverMyDevicesRoom(client) }
        if let id = found {
            if id != myDevicesRoomID {
                myDevicesRoomID = id
                publishRooms()
            }
            return id
        }
        do {
            let id = try await client.createRoom(request: CreateRoomParameters(
                name: Self.myDevicesName, isEncrypted: true, isDirect: false,
                visibility: .private, preset: .privateChat
            ))
            let content = try JSONEncoder().encode(["room_id": id])
            try await client.setAccountData(eventType: Self.myDevicesEventType, content: String(decoding: content, as: UTF8.self))
            myDevicesRoomID = id
            publishRooms()
            return id
        } catch {
            throw ChatServiceError.failed(localized("没能建立“我的设备”，请稍后再试"))
        }
    }

    /// 本机已加入、加密、只有自己一个人、自己建的、名字是“我的设备”的会话（别的设备建的，账号数据还没同步到）。
    /// 查全部房间，不只聊天列表已经加载的那一页。不是自己建的不认：别人建了同名的、人走光了，不能当成自己的。
    private func existingMyDevicesRoom(_ client: Client) async -> String? {
        for room in client.rooms() where room.membership() == .joined && room.rawName() == Self.myDevicesName {
            guard let creators = (try? await room.roomInfo())?.creators, creators == [credentials.userID] else { continue }
            // 人数还没同步到（0）也要问清楚，不然会把别的设备建好的那个跳过、又新建一个。
            // 核对不清（问不到服务器）的也跳过：宁可新建一个，也不往可能有别人的会话里发。
            guard await room.isEncrypted(), await Self.onlyMe(in: room, userID: credentials.userID) == true else { continue }
            return room.id()
        }
        return nil
    }

    /// 房间里已加入或被邀请的人都在这几个人里面（本机记着的成员列表；拿不到算不是）。
    static func onlyMembers(_ allowed: Set<String>, in room: Room) async -> Bool {
        guard let members = try? await room.membersNoSync() else { return false }
        while let chunk = members.nextChunk(chunkSize: 100) {
            if chunk.contains(where: { ($0.membership == .join || $0.membership == .invite) && !allowed.contains($0.userId) }) {
                return false
            }
        }
        return true
    }

    /// 这个房间里是不是只有自己。人数还没同步到（0）时问服务器；问不到是 nil（不知道）。
    private static func onlyMe(in room: Room, userID: String) async -> Bool? {
        let count = room.activeMembersCount()
        if count == 1 { return true }
        if count > 1 { return false }
        guard let members = try? await room.members() else { return nil }
        var others = false
        while let chunk = members.nextChunk(chunkSize: 100) {
            if chunk.contains(where: { $0.userId != userID && ($0.membership == .join || $0.membership == .invite) }) {
                others = true
            }
        }
        return !others
    }

    /// 直接问服务器账号数据里记的“我的设备”（SDK 的 `accountData` 只读本机）。
    /// 服务器说没有（404）返回 nil，可以建；连不上、出错就抛，不建。记着的会话本机还没同步到时先加入一下
    /// （本来就在里面，服务器当成已加入），再按“只有自己”核对。
    private func serverMyDevicesRoom(_ client: Client) async throws -> String? {
        let unreachable = ChatServiceError.failed(localized("暂时连不上服务器，请稍后再试"))
        guard let data = try await serverAccountData(Self.myDevicesEventType, client: client) else { return nil }
        guard let object = try? JSONDecoder().decode([String: String].self, from: data),
              let id = object["room_id"]
        else { throw unreachable }
        let room: Room
        if let local = try? client.getRoom(roomId: id), local.membership() == .joined {
            room = local
        } else {
            do {
                room = try await client.joinRoomById(roomId: id)
            } catch {
                // 服务器明确说进不去（已经退出、被踢、房间没了：M_FORBIDDEN / M_NOT_FOUND）才当成没有、建新的。
                // 断网、被限流、令牌过期这类一时的失败照样不建（#118 第二轮：以前一律建新的，原来的文件都留在旧的里）。
                guard Self.roomIsGone(error) else { throw unreachable }
                return nil
            }
        }
        rememberMyDevices(id)
        guard await Self.onlyMe(in: room, userID: credentials.userID) != false else { return nil }
        return id
    }

    /// 直接问服务器账号数据（SDK 的 `accountData` 只读本机，晚一步才同步到）。没写过（404）是 nil；连不上、出错就抛。
    private func serverAccountData(_ type: String, client: Client) async throws -> Data? {
        let unreachable = ChatServiceError.failed(localized("暂时连不上服务器，请稍后再试"))
        guard let session = try? client.session(), let base = URL(string: session.homeserverUrl) else { throw unreachable }
        // 用户 ID、事件类型各当一段整体转义（和 BeamCore 的接口、server/tests 的 q() 一样）。
        var request = URLRequest(url: base.appending(path: "_matrix/client/v3/user")
            .appending(component: session.userId).appending(path: "account_data").appending(component: type))
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 15
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode
        else { throw unreachable }
        if status == 404 { return nil }
        guard status == 200 else { throw unreachable }
        return data
    }

    /// 加入失败是不是因为这个房间确实进不去了（服务器回了 M_FORBIDDEN 或 M_NOT_FOUND）。
    private static func roomIsGone(_ error: any Error) -> Bool {
        guard case ClientError.MatrixApi(let kind, _, _, _) = error else { return false }
        switch kind {
        case .forbidden, .notFound: return true
        default: return false
        }
    }

    /// 账号数据里记的“我的设备”会话，本机还在里面才算。
    private func loadMyDevicesRoomID(_ client: Client) async -> String? {
        guard
            let json = try? await client.accountData(eventType: Self.myDevicesEventType),
            let object = try? JSONDecoder().decode([String: String].self, from: Data(json.utf8)),
            let id = object["room_id"],
            let room = try? client.getRoom(roomId: id),
            room.membership() == .joined
        else { return nil }
        // 混进了别人也记下来：以后它当普通群显示，但发送照样按“只能有自己”核对，排着的不会发出去。
        rememberMyDevices(id)
        // 别的客户端往里拉了人：不再当“我的设备”（会新建一个），旧的当普通群显示。
        // 核对不清（离线）先照旧认它：打开后 MembershipGate 核对完之前不让发。
        guard await Self.onlyMe(in: room, userID: credentials.userID) != false else { return nil }
        return id
    }

    public func acceptInvite(roomID: String) async throws {
        let client = try await readyClient()
        guard let room = try? client.getRoom(roomId: roomID) else { throw ChatServiceError.roomNotFound }
        guard await join(room, client: client) else { throw ChatServiceError.failed(localized("没能加入，请稍后再试")) }
    }

    /// 接受邀请。私聊的邀请接受以后确认它还算私聊（见 `keepDirect`）。
    private func join(_ room: Room, client: Client) async -> Bool {
        // 加入以后就看不到邀请上写的“这是私聊”和是谁邀请的了，先记下来。
        let inviter = await room.isDirect() ? (try? await room.inviter())?.userId : nil
        do {
            try await room.join()
        } catch {
            // SDK 加入以后还要把它记成私聊，那一步没成也会抛错：人已经进去了就算成功，私聊由下面补记。
            guard room.membership() == .joined else { return false }
        }
        if let inviter { keepDirect(room.id(), with: inviter, client: client) }
        return true
    }

    /// 接受私聊邀请以后，确认服务器的 `m.direct` 里记着它，没有就补上；不然它在自己这边从此是群聊。会漏的两种情况（都是实测）：
    /// SDK 等加入的回应回来了才看“这是不是私聊邀请”，同步先带回“已加入”它就不记了（HTTP/1.1 的服务器上常见）；
    /// 它又是照本机那份改完整份写回去，本机那份要等同步才更新，连着接受两个，后一个会把前一个盖掉。所以这次运行里接受过的一起核对。
    /// 放在后台做，不耽误打开聊天；一次只改一个，免得互相盖掉。
    private func keepDirect(_ roomID: String, with userID: String, client: Client) {
        acceptedDirects[roomID] = userID
        let previous = directChange
        directChange = Task {
            await previous?.value
            for attempt in 0..<3 {
                if attempt > 0 { try? await Task.sleep(for: .seconds(2 << attempt)) }
                guard !tornDown, self.client === client else { return }
                let chats = acceptedDirects.filter { (try? client.getRoom(roomId: $0.key))?.membership() == .joined }
                do {
                    let current = try await serverAccountData(DirectChats.eventType, client: client)
                    guard let content = DirectChats.adding(chats, to: current) else { return }
                    try await client.setAccountData(eventType: DirectChats.eventType, content: content)
                    return
                } catch {
                    continue
                }
            }
        }
    }

    public func declineInvite(roomID: String) async throws {
        let client = try await readyClient()
        guard let room = try? client.getRoom(roomId: roomID) else { throw ChatServiceError.roomNotFound }
        do { try await room.leave() } catch { throw ChatServiceError.failed(localized("没能拒绝，请稍后再试")) }
    }

    // MARK: 会话详情、拉黑、举报

    public func roomDetails(roomID: String) async throws -> RoomDetails {
        let client = try await readyClient()
        guard let room = try? client.getRoom(roomId: roomID), let info = try? await room.roomInfo() else {
            throw ChatServiceError.roomNotFound
        }
        var members: [RoomDetails.Member] = []
        var iterator = try? await room.members()
        // 断网问不到时用本机记着的，不写成“0 位成员”。
        if iterator == nil { iterator = try? await room.membersNoSync() }
        if let iterator {
            while let chunk = iterator.nextChunk(chunkSize: 100) {
                for member in chunk where member.membership == .join || member.membership == .invite {
                    let name = member.displayName.flatMap { $0.isEmpty ? nil : $0 }
                        ?? MatrixUserID(member.userId)?.localpart ?? member.userId
                    members.append(RoomDetails.Member(id: member.userId, name: name))
                }
            }
        }
        let isDirect = info.isDirect && info.activeMembersCount <= 2
        let people = await ChatPeople(of: room, info: info, me: credentials.userID)
        let peer = isDirect ? people.peer : nil
        var peerVerification: PeerVerification = .unverified
        if let peer,
           let identity = try? await client.encryption().userIdentity(userId: peer.id, fallbackToServer: false) {
            if identity.isVerified() {
                peerVerification = .verified
            } else if identity.hasVerificationViolation() {
                peerVerification = .violation
            }
        }
        return RoomDetails(
            id: roomID,
            name: Self.title(of: room, info: info, people: people),
            isDirect: isDirect,
            isEncrypted: await room.isEncrypted(),
            members: members,
            otherUser: peer.map { RoomDetails.Member(id: $0.id, name: $0.name) },
            otherUserLeft: peer != nil && people.present.isEmpty,
            peerVerification: peerVerification,
            canRename: !isDirect && info.powerLevels?.canOwnUserSendState(stateEvent: .roomName) == true
        )
    }

    public func renameRoom(roomID: String, to name: String) async throws {
        let client = try await readyClient()
        guard let room = try? client.getRoom(roomId: roomID) else { throw ChatServiceError.roomNotFound }
        do { try await room.setName(name: name) } catch { throw ChatServiceError.failed(localized("没改成群名，请稍后再试")) }
    }

    public func leave(roomID: String) async throws {
        let client = try await readyClient()
        guard let room = try? client.getRoom(roomId: roomID) else { throw ChatServiceError.roomNotFound }
        do { try await room.leave() } catch { throw ChatServiceError.failed(localized("没能退出，请稍后再试")) }
        acceptedDirects[roomID] = nil
        warmRooms.remove(roomID)
        // 退出后再“忘掉”，列表里就不再有它；失败了也只是还留着一条已退出的记录。
        try? await room.forget()
    }

    public func setPinned(roomID: String, _ pinned: Bool) async throws {
        let client = try await readyClient()
        guard let room = try? client.getRoom(roomId: roomID) else { throw ChatServiceError.roomNotFound }
        do {
            try await room.setIsFavourite(isFavourite: pinned, tagOrder: nil)
        } catch {
            throw ChatServiceError.failed(pinned ? localized("没能置顶，请稍后再试") : localized("没能取消置顶，请稍后再试"))
        }
        await refreshSummary(roomID: roomID)
    }

    public func setMuted(roomID: String, _ muted: Bool) async throws {
        _ = try await readyClient()
        guard let pushRules else { throw ChatServiceError.unavailable }
        do {
            // 取消静音回到默认的提醒方式（私聊、群聊各自的默认），不自己挑一种。
            if muted {
                try await pushRules.setRoomNotificationMode(roomId: roomID, mode: .mute)
            } else {
                try await pushRules.restoreDefaultRoomNotificationMode(roomId: roomID)
            }
        } catch {
            throw ChatServiceError.failed(muted ? localized("没能静音，请稍后再试") : localized("没能取消静音，请稍后再试"))
        }
        await refreshSummary(roomID: roomID)
    }

    public func setRead(roomID: String, _ read: Bool, publicly: Bool) async throws {
        let client = try await readyClient()
        guard let room = try? client.getRoom(roomId: roomID) else { throw ChatServiceError.roomNotFound }
        do {
            if read {
                // 发已读回执到最新一条（SDK 也会清掉“标为未读”）；再显式清一次，回执没变时也清得掉。
                try await room.markAsRead(receiptType: publicly ? .read : .readPrivate)
                try await room.setUnreadFlag(newValue: false)
            } else {
                try await room.setUnreadFlag(newValue: true)
            }
        } catch {
            throw ChatServiceError.failed(read ? localized("没能标为已读，请稍后再试") : localized("没能标为未读，请稍后再试"))
        }
        // 等同步把这个标记带回本机（一般几十毫秒）再算完：SDK 照本机现在的样子决定要不要发，不等的话，
        // 标成未读马上又标已读，第二下以为本来就是已读，没发出去（实测）。
        let deadline = ContinuousClock.now + .seconds(2)
        while (try? await room.roomInfo())?.isMarkedUnread == read, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        await refreshSummary(roomID: roomID)
    }

    public func block(userID: String) async throws {
        guard userID != credentials.userID else { throw ChatServiceError.failed(localized("没能拉黑，请稍后再试")) }
        try await changeBlockedUsers(failure: localized("没能拉黑，请稍后再试")) { $0.insert(userID) }
        // 留着的会话里还有这个人的消息：都重新打开，按新的名单来。
        warmRooms.removeAll()
    }

    public func unblock(userID: String) async throws {
        try await changeBlockedUsers(failure: localized("没能取消拉黑，请稍后再试")) { $0.remove(userID) }
        warmRooms.removeAll()
    }

    /// 直接问服务器。问不到就抛错，不当成“没有屏蔽任何人”。
    public func blockedUsers() async throws -> [String] {
        let client = try await readyClient()
        do { return try await client.ignoredUsers() } catch { throw ChatServiceError.failed(localized("暂时连不上服务器，请稍后再试")) }
    }

    /// 改屏蔽名单：问服务器现在的名单，改完整份写回去，一次只改一个。
    /// 不用 SDK 的 `ignoreUser` / `unignoreUser`：它们照本机存的名单改，写完也不更新本机那份，要等同步回来才是新的。
    /// 连着取消屏蔽两个人，第二次写回去的名单里还有第一个，他又被屏蔽了；别的设备刚拉黑的人也会这样被放出来。
    private func changeBlockedUsers(
        failure: String, _ change: @escaping @Sendable (inout Set<String>) -> Void
    ) async throws {
        let client = try await readyClient()
        let previous = blockedUsersChange
        let task = Task<Void, Error> {
            _ = await previous?.result
            var users = Set(try await client.ignoredUsers())
            let current = users
            change(&users)
            guard users != current else { return }
            try await client.setAccountData(
                eventType: Self.blockedUsersEventType, content: try Self.blockedUsersContent(users))
        }
        blockedUsersChange = task
        do { try await task.value } catch { throw ChatServiceError.failed(failure) }
    }

    /// 屏蔽名单写成账号数据的样子：`{"ignored_users": {"@amy:example.com": {}}}`。
    static func blockedUsersContent(_ users: Set<String>) throws -> String {
        let list = Dictionary(uniqueKeysWithValues: users.map { ($0, [String: String]()) })
        return String(decoding: try JSONEncoder().encode(["ignored_users": list]), as: UTF8.self)
    }

    public func report(userID: String, reason: String) async throws {
        let client = try await readyClient()
        do { try await client.reportUser(userId: userID, reason: reason) } catch { throw ChatServiceError.failed(localized("没能举报，请稍后再试")) }
    }

    public func report(roomID: String, reason: String) async throws {
        let client = try await readyClient()
        guard let room = try? client.getRoom(roomId: roomID) else { throw ChatServiceError.roomNotFound }
        do { try await room.reportRoom(reason: reason) } catch { throw ChatServiceError.failed(localized("没能举报，请稍后再试")) }
    }

    // MARK: 自己的资料

    public nonisolated func ownProfile() -> AsyncStream<OwnProfile> {
        profileBroadcast.subscribe()
    }

    public func setDisplayName(_ name: String) async throws {
        let client = try await readyClient()
        do { try await client.setDisplayName(name: name) } catch { throw ChatServiceError.failed(localized("没改成，请稍后再试")) }
        await refreshProfile()
    }

    public func setAvatar(_ data: Data, mimeType: String) async throws {
        let client = try await readyClient()
        do { try await client.uploadAvatar(mimeType: mimeType, data: data) } catch { throw ChatServiceError.failed(localized("头像没传上去，请稍后再试")) }
        await refreshProfile()
    }

    // MARK: 附件缓存

    private var downloadsFolder: URL { paths.cache.appending(path: "Downloads", directoryHint: .isDirectory) }

    public func attachmentCacheSize() async -> Int64 {
        let folder = downloadsFolder
        return await Task.detached(priority: .utility) { AttachmentCache.size(of: folder) }.value
    }

    public func clearAttachmentCache() async {
        let folder = downloadsFolder
        // 清之前就在下的作废：下完了也不再落盘，不然刚清掉又冒出来（#185）。
        files.clear(folder)
    }

    private func refreshProfile() async {
        guard let client, let profile = try? await client.getProfile(userId: credentials.userID) else { return }
        await apply(profile)
    }

    public func avatarThumbnail(_ url: String) async -> Data? {
        guard let client, let source = try? MediaSource.fromUrl(url: url) else { return nil }
        // 列表里 44pt，三倍屏 132px：要 192 的缩略图够清楚；服务器不出缩略图就下原图。
        if let thumbnail = try? await client.getMediaThumbnail(mediaSource: source, width: 192, height: 192, animated: false) {
            return thumbnail
        }
        return try? await client.getMediaContent(mediaSource: source, progressWatcher: nil)
    }

    /// 头像地址变了才重新下载；下载失败不记地址，下次资料更新或刷新时再试。
    private func apply(_ update: UserProfile) async {
        // 下载头像要等；等的时候来了更新的资料，就丢掉这次的结果，免得旧头像盖掉新的。
        profileGeneration += 1
        let generation = profileGeneration
        var next = profile
        var nextURL = avatarURL
        next.displayName = update.displayName
        if update.avatarUrl != avatarURL {
            if let url = update.avatarUrl {
                if let client, let source = try? MediaSource.fromUrl(url: url) {
                    // 服务器不出缩略图就下原图。
                    let data: Data? = if let thumbnail = try? await client.getMediaThumbnail(
                        mediaSource: source, width: 512, height: 512, animated: false) {
                        thumbnail
                    } else {
                        try? await client.getMediaContent(mediaSource: source, progressWatcher: nil)
                    }
                    if let data {
                        next.avatar = data
                        nextURL = url
                    }
                }
            } else {
                next.avatar = nil
                nextURL = nil
            }
        }
        guard generation == profileGeneration else { return }
        avatarURL = nextURL
        guard next != profile else { return }
        profile = next
        profileBroadcast.send(next)
    }

    // MARK: 聊天恢复密码

    public nonisolated func recoveryStatus() -> AsyncStream<RecoveryStatus> {
        recoveryBroadcast.subscribe()
    }

    static func status(_ state: RecoveryState) -> RecoveryStatus {
        switch state {
        case .unknown: .unknown
        case .enabled: .enabled
        case .disabled: .disabled
        case .incomplete: .needsRecoveryKey
        }
    }

    public func enableRecovery() async throws -> String {
        let encryption = try await readyClient().encryption()
        await encryption.waitForE2eeInitializationTasks()
        do {
            // 不等钥匙全传完就把恢复密码给用户（传的进度 SDK 有上游 bug，total 总等于已传数），后台继续传。
            return try await encryption.enableRecovery(waitForBackupsToUpload: false, key: nil, progressListener: RecoveryProgress())
        } catch {
            if String(describing: error).contains("BackupExistsOnServer") {
                throw ChatServiceError.failed(localized("这个账号在别的设备上已经开启过，输入那时保存的聊天恢复密码就行"))
            }
            throw ChatServiceError.failed(localized("没开成，请稍后再试"))
        }
    }

    public func resetRecoveryKey() async throws -> String {
        let encryption = try await readyClient().encryption()
        do {
            return try await encryption.resetRecoveryKey()
        } catch {
            throw ChatServiceError.failed(localized("没换成，请稍后再试"))
        }
    }

    public func recover(with key: String) async throws {
        let encryption = try await readyClient().encryption()
        await encryption.waitForE2eeInitializationTasks()
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            // 只用 recover：recoverAndFixBackup 在备份对不上（SDK 里网络出错也可能走到这）时会删掉服务器上的备份重建，
            // 新设备还没拿到以前的钥匙，删了就再也找不回以前的消息。
            try await encryption.recover(recoveryKey: trimmed)
        } catch RecoveryError.Client {
            throw ChatServiceError.failed(localized("暂时连不上服务器，请稍后再试"))
        } catch {
            // 密钥库的错误里既有密码不对，也有网络问题（SDK 包在一起），不敢断定是密码错。
            throw ChatServiceError.wrongRecoveryKey
        }
    }

    // MARK: 忘了恢复密码：重置加密身份

    /// 进行中的重置：一次只有一个。`id` 区分前后两次，等服务器的时候被取消或换成新的一次，旧的就作废。
    private struct PendingIdentityReset {
        let id = UUID()
        /// nil：服务器不要求确认，`resetIdentity()` 已经重置好了，只差开新的恢复密码。
        let handle: IdentityResetHandle?
    }

    private var identityReset: PendingIdentityReset?
    /// 正在开始或提交（把密码或批准交给服务器）：这时不能再开始一次，也不能半路取消。
    private var identityResetBusy = false

    public func startIdentityReset() async throws -> IdentityResetAuth {
        guard !identityResetBusy else { throw ChatServiceError.failed(localized("正在重置，请稍等")) }
        identityResetBusy = true
        defer { identityResetBusy = false }
        let encryption = try await readyClient().encryption()
        await encryption.waitForE2eeInitializationTasks()
        await dropIdentityReset()
        let handle: IdentityResetHandle?
        do {
            handle = try await encryption.resetIdentity()
        } catch {
            throw ChatServiceError.failed(localized("暂时没法重置，请稍后再试"))
        }
        try checkAlive()
        let pending = PendingIdentityReset(handle: handle)
        identityReset = pending
        guard let handle else { return .none }
        switch handle.authType() {
        case .uiaa:
            return .password
        case .oAuth(let info):
            guard let url = URL(string: info.approvalUrl) else {
                await dropIdentityReset()
                throw ChatServiceError.failed(localized("暂时没法重置，请稍后再试"))
            }
            return .browser(url)
        }
    }

    public func finishIdentityReset(password: String?, enableRecovery: Bool) async throws -> String? {
        // 没开始过、或者已经取消了：不能直接开新的恢复密码（旧身份还在，开出来的密码对不上）。
        guard !identityResetBusy else { throw ChatServiceError.failed(localized("正在重置，请稍等")) }
        guard let pending = identityReset else { throw ChatServiceError.failed(localized("重置已经取消了，请重新开始")) }
        identityResetBusy = true
        defer { identityResetBusy = false }
        if let handle = pending.handle {
            let auth: AuthData
            switch handle.authType() {
            case .uiaa(let info):
                guard let password, !password.isEmpty else { throw ChatServiceError.failed(localized("输入登录密码")) }
                auth = .password(passwordDetails: AuthDataPasswordDetails(
                    identifier: String(describing: credentials.userID), password: password, session: info.session))
            case .oAuth(let info):
                auth = .oAuth(session: info.session)
            }
            do {
                // SDK 依次：删掉旧的密钥备份和恢复密码 → 换新的交叉签名身份（这台设备成了已验证）→ 原来开着备份就重新开。
                try await handle.reset(auth: auth)
            } catch {
                let text = String(describing: error)
                if text.contains("M_FORBIDDEN") || text.localizedCaseInsensitiveContains("forbidden") {
                    throw ChatServiceError.failed(localized("登录密码不对"))
                }
                throw ChatServiceError.failed(localized("没重置成，请稍后再试"))
            }
        }
        // 等服务器的时候退出了、或者这一次被取消（SDK 取消后 reset 也照样返回成功）：不再往下开。
        try checkAlive()
        guard identityReset?.id == pending.id else { throw ChatServiceError.failed(localized("重置已经取消了，请重新开始")) }
        guard enableRecovery else {
            identityReset = nil
            return nil
        }
        // 身份已经换好，只差开新的备份密钥（旧的已经作废）。开失败了（比如断网）留着这一步：
        // 再提交一次直接重试开备份，不用再走一遍重置。
        let resetDone = PendingIdentityReset(handle: nil)
        identityReset = resetDone
        let key = try await self.enableRecovery()
        if identityReset?.id == resetDone.id { identityReset = nil }
        return key
    }

    /// 正在提交时不取消：服务器那边可能已经换了身份，半路停下反而不知道停在哪。
    public func cancelIdentityReset() async {
        guard !identityResetBusy else { return }
        await dropIdentityReset()
    }

    private func dropIdentityReset() async {
        guard let pending = identityReset else { return }
        identityReset = nil
        await pending.handle?.cancel()
    }

    public func signOutRisk() async -> SignOutRisk {
        guard let client else { return .unknown }
        let encryption = client.encryption()
        if encryption.recoveryState() == .enabled { return .none }
        // 没开恢复密码一律提醒：SDK 的 isLastDevice 只数设备，不管别的设备手里有没有历史钥匙（#118）。
        // 最后一台说得更重：以前的消息全都没了。
        do {
            return try await encryption.isLastDevice() ? .losesHistory : .noRecovery
        } catch {
            return .unknown
        }
    }

    public func finishBackupUpload(timeout: Duration) async -> Bool {
        guard let client else { return true }
        let encryption = client.encryption()
        guard encryption.recoveryState() == .enabled else { return true }
        // 不用 TaskGroup：SDK 的调用不响应取消，TaskGroup 退出时还得等它结束，超时就形同虚设。
        // 谁先回来算谁的，SDK 那边让它自己跑完。
        return await withCheckedContinuation { continuation in
            let once = FirstResult(continuation)
            Task {
                do {
                    try await encryption.waitForBackupUploadSteadyState(progressListener: nil)
                    once.resume(true)
                } catch {
                    once.resume(false)
                }
            }
            Task {
                try? await Task.sleep(for: timeout)
                once.resume(false)
            }
        }
    }

    // MARK: 扫码登录电脑

    public func grantQRLogin(_ qrCode: Data) async throws -> any QRGrant {
        let client = try await readyClient()
        // 二维码是电脑（新设备）显示的才对；已登录设备显示的那种（reciprocate）Beam 不用。
        guard let data = try? QrCodeData.fromBytes(bytes: qrCode), data.intent() == .login else {
            throw QRLoginError.notLoginCode
        }
        // 审批页只认自己服务器的（#181）：先问好签发方是谁，问不到就不开始。
        var issuer = credentials.oauthIssuer
        if issuer == nil { issuer = await MatrixAccountClient().oauthIssuer(homeserver: credentials.homeserver) }
        guard let issuer else { throw QRLoginError(localized("连不上服务器，检查网络后再扫一次")) }
        return try MatrixQRGrant(client: client, qrCode: data, issuer: issuer)
    }

    // MARK: 设备验证

    public nonisolated func deviceVerification() -> AsyncStream<DeviceVerification> {
        verificationBroadcast.subscribe()
    }

    public nonisolated func verificationEvents() -> AsyncStream<VerificationEvent> {
        verificationRelay.subscribe()
    }

    public func deviceRemovalURL(_ deviceID: String) async -> URL? {
        guard let client, let text = try? await client.accountUrl(action: .deviceDelete(deviceId: deviceID)) else { return nil }
        // try? 把“没有地址”（nil）和“出错”压成同一个 nil。
        return URL(string: text)
    }

    public func accountDeactivationURL() async -> URL? {
        guard let client, let text = try? await client.accountUrl(action: .accountDeactivate) else { return nil }
        return URL(string: text)
    }

    public func canVerifyWithOtherDevice() async -> Bool? {
        guard let client else { return nil }
        return try? await client.encryption().hasDevicesToVerifyAgainst()
    }

    public func requestVerification() async throws {
        let controller = try await readyVerificationController()
        verificationDelegate?.beginFlow()
        do {
            try await controller.requestDeviceVerification()
        } catch {
            throw ChatServiceError.failed(localized("没发出验证请求，稍后再试"))
        }
    }

    public func requestUserVerification(userID: String) async throws {
        let client = try await readyClient()
        guard client.encryption().verificationState() == .verified else {
            throw ChatServiceError.failed(localized("先验证你自己的这台设备（或输入聊天恢复密码），才能验证好友身份"))
        }
        guard let identity = try? await client.encryption().userIdentity(userId: userID, fallbackToServer: true) else {
            throw ChatServiceError.failed(localized("还没拿到对方的加密身份，等对方登录发过消息后再试"))
        }
        if identity.isVerified() {
            throw ChatServiceError.failed(localized("对方的身份已经验证过了"))
        }
        let controller = try await readyVerificationController()
        verificationDelegate?.beginFlow()
        do {
            try await controller.requestUserVerification(userId: userID)
        } catch {
            throw ChatServiceError.failed(localized("没发出验证请求，稍后再试"))
        }
    }

    public func acceptVerification(_ request: VerificationRequest) async throws {
        let controller = try await readyVerificationController()
        // 轮次当场记下（#70）：后面两次 await 期间可能已经取消、开了新的一轮，延迟任务不能绑到新的那轮上。
        let delegate = verificationDelegate
        let round = delegate?.beginFlow()
        do {
            // 先认领这个请求，accept 才知道接的是哪个（不认领 accept 什么也不做）。
            try await controller.acknowledgeVerificationRequest(senderId: request.senderID, flowId: request.flowID)
            try await controller.acceptVerificationRequest()
        } catch {
            let hint = request.isOwnDevice ? localized("在另一台设备上重新发起") : localized("请对方重新发起")
            throw ChatServiceError.failed(localized("没接上这次验证，可能已经过期了。\(hint)"))
        }
        // 发起的一方一般会自己开始比对（Beam 是自动的，有的客户端要用户点一下）；
        // 3 秒还没开始就由这边开始。对方已经开始了的话 SDK 什么也不做。
        // 只认这一轮：等的时候取消了、又开了新的一轮，就不去动新的那轮。
        guard let delegate, delegate.currentRound == round else { return }
        Task {
            try? await Task.sleep(for: .seconds(3))
            guard delegate.currentRound == round, !delegate.hasStartedSas else { return }
            try? await controller.startSasVerification()
        }
    }

    public func declineVerification(_ request: VerificationRequest) async {
        guard let controller = try? await readyVerificationController() else { return }
        verificationDelegate?.beginFlow()
        // 认领了才能取消这个请求（控制器只能取消它手上的那个）。
        guard (try? await controller.acknowledgeVerificationRequest(senderId: request.senderID, flowId: request.flowID)) != nil
        else { return }
        try? await controller.cancelVerification()
    }

    public func confirmVerification(matches: Bool) async throws {
        guard let controller = verificationController else { throw ChatServiceError.unavailable }
        do {
            if matches {
                try await controller.approveVerification()
            } else {
                try await controller.declineVerification()
            }
        } catch {
            throw ChatServiceError.failed(localized("没成功，再试一次"))
        }
    }

    public func cancelVerification() async {
        verificationDelegate?.endFlow()
        try? await verificationController?.cancelVerification()
    }

    /// 启动时：等加密层初始化完拿控制器；拿不到（比如还没连上）隔一会儿再试，不等到用户点“验证”才补拿。
    private func prepareVerificationController() async {
        guard let client else { return }
        await client.encryption().waitForE2eeInitializationTasks()
        for attempt in 0..<6 {
            guard !Task.isCancelled, !tornDown, self.client === client else { return }
            await setUpVerificationController()
            if verificationController != nil { return }
            try? await Task.sleep(for: .seconds(2 << attempt))
        }
    }

    /// 拿验证控制器、挂上代理。只拿一次，常驻持有（加密层初始化完之后才能拿）。
    private func setUpVerificationController() async {
        guard verificationController == nil, !tornDown, let client else { return }
        guard let controller = try? await client.getSessionVerificationController(),
              verificationController == nil, !tornDown, self.client === client else { return }
        let delegate = VerificationDelegate(
            ownUserID: credentials.userID,
            relay: verificationRelay,
            controller: controller,
            canAcceptPeer: { [weak self] senderID in
                await self?.sharesJoinedEncryptedRoom(with: senderID) ?? false
            }
        )
        controller.setDelegate(delegate: delegate)
        verificationController = controller
        verificationDelegate = delegate
    }

    /// 只接未拉黑、且和自己同在一个已加入加密聊天里的人发来的身份验证请求，挡住陌生人的骚扰弹窗。
    private func sharesJoinedEncryptedRoom(with senderID: String) async -> Bool {
        guard let client, !tornDown else { return false }
        if ((try? await client.ignoredUsers()) ?? []).contains(senderID) { return false }
        for room in client.rooms() where room.membership() == .joined {
            guard await room.isEncrypted(), let iterator = try? await room.membersNoSync() else { continue }
            while let chunk = iterator.nextChunk(chunkSize: 100) {
                if chunk.contains(where: { $0.userId == senderID && $0.membership == .join }) {
                    return true
                }
            }
        }
        return false
    }

    private func readyVerificationController() async throws -> SessionVerificationController {
        if let verificationController { return verificationController }
        let client = try await readyClient()
        await client.encryption().waitForE2eeInitializationTasks()
        await setUpVerificationController()
        guard let verificationController else { throw ChatServiceError.failed(localized("暂时连不上服务器，请稍后再试")) }
        return verificationController
    }

    /// 还没连上就先等这次启动（启动是幂等的），而不是直接报错。
    func readyClient() async throws -> Client {
        // 退到后台放开了 Client：等回到前台 start() 重建，不在后台建（页面离开时这里跟着取消）。
        while suspended {
            try await Task.sleep(for: .milliseconds(300))
            try checkAlive()
        }
        if client == nil {
            do { try await start() } catch { throw ChatServiceError.failed(localized("暂时连不上服务器，请稍后再试")) }
        }
        guard let client else { throw ChatServiceError.failed(localized("暂时连不上服务器，请稍后再试")) }
        return client
    }
}

// MARK: - 会话

final class MatrixChatRoom: ChatRoom {
    let id: String
    private let room: Room
    private let client: Client
    private let timeline: Timeline
    private let state: TimelineState
    private let handle: Mutex<TaskHandle?> = Mutex(nil)
    private let identityHandle: Mutex<TaskHandle?> = Mutex(nil)
    /// 后台订阅身份变化的任务（订不上会一直退避重试），关会话时取消。
    private let identitySubscription: Mutex<Task<Void, Never>?> = Mutex(nil)
    /// 身份变了、还没确认的人。`round` 每次 SDK 报来变化加一：确认期间对方又变了一次，确认完不会把新的那次删掉。
    private struct Violation {
        var state: IdentityState
        var name: String
        var round: Int
        /// 第一次出现的先后，界面按这个排，不因为名字排序跳来跳去。
        var order: Int
        /// 这一轮报来时对方身份的 master key。确认时核对它：对方在这期间又换了身份，不能把新的那个顺手认下。
        var masterKey: String?
    }
    private let violations = Mutex<[String: Violation]>([:])
    private let violationCounter = Mutex(0)
    private let identityBroadcast = Broadcast<[IdentityChange]>()
    /// 这一个会话窗口在 gate 里的登记名（同一个会话可能开着好几个窗口）。
    private let identityInstance = UUID().uuidString
    /// 要不要按身份变化挡发送：加密的会话才挡（服务器管理房间不加密，没有“给谁分钥匙”的问题）。
    private let gatesIdentity: Bool
    /// 身份订阅订上、SDK 报完当前状态了。之前不知道有没有人换了身份，发送队列先停着（消息照样能排进去）。
    private let identityReady = Mutex(false)
    /// 这个账号自己的缓存目录：下载的附件放在这里，退出登录时随库一起删。
    private let cache: URL
    private let gate: MembershipGate
    private let files: AccountFiles

    private init(
        room: Room, client: Client, timeline: Timeline, cache: URL, gate: MembershipGate, files: AccountFiles,
        ids: MessageIDs, gatesIdentity: Bool = false
    ) {
        id = room.id()
        self.gatesIdentity = gatesIdentity
        self.room = room
        self.client = client
        self.timeline = timeline
        self.cache = cache
        self.gate = gate
        self.files = files
        state = TimelineState(ownUserID: (try? client.userId()) ?? "", ids: ids)
    }

    /// 是不是用现在这个 Client 打开的（退到后台放开过、重建了的就不能再用）。
    func belongs(to client: Client) -> Bool { self.client === client }

    func membershipWarning() -> AsyncStream<String?> {
        gate.warnings(for: id)
    }

    /// 只在加密的会话里收发（产品要求全部端到端加密）：没加密的先开启加密，没权限开就不让打开。
    /// 唯一的例外是服务器管理房间（`requiresEncryption: false`）：tuwunel 禁止它加密。
    /// - Parameter mediaOnly: 只看照片、视频、文件和语音（“照片和文件”页）：时间线只留这几种消息、不跟已读、
    ///   不报解不开的；只读，不开启加密、不订身份变化。
    static func open(
        _ room: Room, client: Client, cache: URL, gate: MembershipGate, files: AccountFiles, ids: MessageIDs,
        requiresEncryption: Bool = true, mediaOnly: Bool = false
    ) async throws -> MatrixChatRoom {
        if mediaOnly {
            let timeline = try await room.timelineWithConfiguration(configuration: TimelineConfiguration(
                focus: .live(hideThreadedEvents: false),
                filter: .onlyMessage(types: [.image, .video, .file, .audio]),
                internalIdPrefix: "media",
                dateDividerMode: .daily,
                trackReadReceipts: .disabled,
                reportUtds: false))
            let chat = MatrixChatRoom(room: room, client: client, timeline: timeline, cache: cache, gate: gate, files: files, ids: ids)
            let handle = await chat.timeline.addListener(listener: chat.state)
            chat.handle.withLock { $0 = handle }
            chat.identityBroadcast.send([])
            return chat
        }
        var state = (try? await room.latestEncryptionState()) ?? .unknown
        if state == .unknown {
            state = await room.isEncrypted() ? .encrypted : .notEncrypted
        }
        if requiresEncryption, state != .encrypted {
            do {
                try await room.enableEncryption()
            } catch {
                throw ChatServiceError.failed(localized("这个聊天没有开启加密，你也没有权限开启。Beam 只在加密的聊天里收发消息。"))
            }
        }
        let chat = MatrixChatRoom(
            room: room, client: client, timeline: try await room.timeline(), cache: cache, gate: gate, files: files, ids: ids,
            gatesIdentity: requiresEncryption)
        let handle = await chat.timeline.addListener(listener: chat.state)
        chat.handle.withLock { $0 = handle }
        chat.identityBroadcast.send([])
        // 没订上身份变化之前不知道有没有人换了身份：先停住发送队列（#118）。SDK 只拦“验证过又变了”的人，
        // 没验证过的人换了身份（pinViolation）它照样给新设备分钥匙（上游 share_strategy.rs），只能 Beam 自己拦。
        chat.updateIdentityGate()
        // 身份订阅放到后台：消息先出来，不让订不上的重试拖住会话（#70）。
        // 只弱引用会话：一直订不上时也不拖住它释放（释放时 close 会取消这个任务）。
        let subscription = Task { [weak chat] in
            var attempt = 0
            while !Task.isCancelled {
                guard let current = chat else { return }
                if await current.subscribeToIdentityChanges() { return }
                try? await Task.sleep(for: .seconds(min(60, 2 << min(attempt, 5))))
                attempt += 1
            }
        }
        chat.identitySubscription.withLock { $0 = subscription }
        return chat
    }

    /// 订阅时 SDK 先报一遍现在有身份问题的人，之后跟着变。订不上由 `open` 里的任务隔一会儿再试
    /// （2、4、8…最长 60 秒，会话关了就停）：订不上顶上就不会有确认入口，卡住的消息就一直发不出去。
    /// - Returns: 不用再试了（订上了，或者会话已经关了）。
    private func subscribeToIdentityChanges() async -> Bool {
        guard let handle = try? await room.subscribeToIdentityStatusChanges(listener: IdentityStatusUpdates { [weak self] changes in
            self?.identityStatusChanged(changes)
        }) else { return Task.isCancelled }
        // 等订阅回来时会话已经关了：别留着它。
        if Task.isCancelled {
            handle.cancel()
            return true
        }
        identityHandle.withLock { $0 = handle }
        // SDK 订阅返回时已经算好了当前状态（create_stream 里 RoomIdentityState::new 在返回前 await 完），
        // 但第一批（有人身份不对才有）是 ffi spawn 的任务第一次 poll 时推来的，中间没有别的 await。
        // 没人有问题时 SDK 什么也不推，26.12.07 的 FFI 也没有“当前状态”快照或 pinViolation 的查询
        // （UserIdentity 只有 hasVerificationViolation / isVerified），所以只能等一会儿再放行。
        // 1.5 秒对“spawn 之后第一次 poll”很宽裕；这段时间消息照样能排进队列，只是晚一点发。
        // 上游有快照接口以后换掉（Codex 审查）。
        try? await Task.sleep(for: .milliseconds(1500))
        if Task.isCancelled { return true }
        identityReady.withLock { $0 = true }
        updateIdentityGate()
        return true
    }

    /// 把这个窗口看到的身份状态告诉 gate：有人没确认就停住队列、发送前拦下；没订上先停队列不拦。
    /// 读状态和写 gate 在 violations 这把锁里一气做完（Codex 审查）：不然读完“没问题”之后 SDK 报来新的违规、
    /// 先写了 blocked，这边再拿旧快照写 clear，队列就开了。每次改 violations 之后都会再叫这里，最后写的总是最新的。
    /// gate 的锁不会回头拿 violations，不会死锁。
    private func updateIdentityGate() {
        guard gatesIdentity else { return }
        violations.withLock { violations in
            let ready = identityReady.withLock { $0 }
            gate.setIdentity(room, instance: identityInstance, !violations.isEmpty ? .blocked : ready ? .clear : .pending)
        }
    }

    func identityChanges() -> AsyncStream<[IdentityChange]> {
        identityBroadcast.subscribe()
    }

    /// 状态当场按 SDK 推来的顺序记下；新出现的先查好显示名再推给界面，不先闪一下 Matrix ID。
    /// 每一轮都记下当时的身份（master key），确认的就是这一个。
    private func identityStatusChanged(_ changes: [IdentityStatusChange]) {
        var added: [String] = []
        var rounds: [(userID: String, round: Int)] = []
        violations.withLock { violations in
            for change in changes {
                switch change.changedTo {
                case .pinViolation, .verificationViolation:
                    let round = violationCounter.withLock { counter in
                        counter += 1
                        return counter
                    }
                    rounds.append((change.userId, round))
                    if var existing = violations[change.userId] {
                        existing.state = change.changedTo
                        existing.round = round
                        existing.masterKey = nil
                        violations[change.userId] = existing
                    } else {
                        violations[change.userId] = Violation(state: change.changedTo, name: change.userId, round: round, order: round)
                        added.append(change.userId)
                    }
                case .pinned, .verified:
                    violations.removeValue(forKey: change.userId)
                }
            }
        }
        // 当场停发送，不等查显示名。
        updateIdentityGate()
        if !rounds.isEmpty {
            Task { await recordMasterKeys(rounds) }
        }
        guard !added.isEmpty else {
            publishViolations()
            return
        }
        Task {
            for userID in added {
                let name = (try? await room.memberDisplayName(userId: userID)) ?? nil
                violations.withLock { violations in
                    violations[userID]?.name = name.flatMap { $0.isEmpty ? nil : $0 } ?? localized("对方")
                }
            }
            publishViolations()
        }
    }

    /// SDK 报来变化时本地已经存好了新身份，只读本地。查完对方又变了（round 不一样）就不记，等新一轮的。
    private func recordMasterKeys(_ rounds: [(userID: String, round: Int)]) async {
        for (userID, round) in rounds {
            guard let identity = try? await client.encryption().userIdentity(userId: userID, fallbackToServer: false),
                let key = identity.masterKey()
            else { continue }
            violations.withLock { violations in
                if violations[userID]?.round == round { violations[userID]?.masterKey = key }
            }
        }
    }

    /// 拍快照和推送在同一把锁里：查名字的任务和 SDK 回调同时推时，晚推的不会是旧快照。
    private func publishViolations() {
        violations.withLock { violations in
            identityBroadcast.send(
                violations.sorted { $0.value.order < $1.value.order }.map {
                    IdentityChange(userID: $0.key, name: $0.value.name, round: $0.value.round)
                })
        }
        updateIdentityGate()
    }

    /// 服务器上对方现在的 master key（`POST /keys/query`）。服务器没有这个人的交叉签名身份时是 nil；
    /// 连不上、服务器出错时抛错。和 SDK 的 `masterKey()` 一样是不带填充的 base64。
    private func serverMasterKey(of userID: String) async throws -> String? {
        let session = try client.session()
        guard let base = URL(string: session.homeserverUrl) else { throw URLError(.badURL) }
        var request = URLRequest(url: base.appending(path: "_matrix/client/v3/keys/query"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["device_keys": [userID: [String]()]])
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let body = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw URLError(.badServerResponse) }
        guard let master = (body["master_keys"] as? [String: Any])?[userID] as? [String: Any],
              let keys = master["keys"] as? [String: String], keys.count == 1
        else { return nil }
        return keys.values.first
    }

    /// 好友换了设备（最常见的是 pinViolation：M2 没有“验证好友”，身份是第一次见到时记住的）：记住新的。
    /// 验证过又变了的（verificationViolation）：撤掉以前的验证。
    /// 都确认完了：因为身份问题没发出去的消息自动重发，再重新打开发送（人数不对的照样不开）。
    func acceptIdentityChanges(_ changes: [IdentityChange]) async throws {
        for change in changes {
            let userID = change.userID
            guard let violation = violations.withLock({ $0[userID] }) else { continue }
            // 用户点确认时看到的是第 change.round 次，现在已经是新的一次（对方又换了，或者这边刚补记了 key）：
            // 不认，把新的推给界面让用户再看一眼（#118：以前只传 userID，会顺手认下用户没看到的那次）。
            guard violation.round == change.round else {
                publishViolations()
                throw ChatServiceError.failed(localized("对方的身份刚刚又变了，请再确认一次"))
            }
            // 报来时没记上 key（异步读还没完或本地读失败）：先读本地现在存的那个。
            var shownKey = violation.masterKey
            if shownKey == nil {
                shownKey = (try? await client.encryption().userIdentity(userId: userID, fallbackToServer: false))?.masterKey()
            }
            // 对方现在在服务器上的身份：直接问 `/keys/query`。SDK 的 `userIdentity(fallbackToServer: true)` 本地有就
            // 直接返回本地的（matrix-sdk-ffi encryption.rs），本机还没同步到对方又换的那次时，拿到的还是旧的（#118 第二轮）。
            let serverKey: String?
            do {
                serverKey = try await serverMasterKey(of: userID)
            } catch {
                throw ChatServiceError.failed(localized("连不上服务器，连上网后再试"))
            }
            guard let identity = try? await client.encryption().userIdentity(userId: userID, fallbackToServer: false),
                  let serverKey else {
                throw ChatServiceError.failed(localized("暂时没法确认，请稍后再试"))
            }
            // 服务器上已经是更新的身份，本机还没同步到：现在确认认下的是本机这个旧的，等本机跟上再确认。
            guard identity.masterKey() == serverKey else {
                throw ChatServiceError.failed(localized("正在同步对方最新的身份，稍等一下再确认"))
            }
            // 用户看到提示后对方又换了身份：现在的已经是新的，不能认。留着新的那次让用户再确认。
            // 本地一直读不到当时的 key（shownKey 是 nil）也不认：记下现在这个，让用户再点一次确认的就是它。
            let current = violations.withLock { $0[userID]?.round }
            guard let shownKey, serverKey == shownKey, current == violation.round else {
                // 已经在违规状态时对方又换了一次，SDK 不会再报（状态没变就不报）：自己记下新的一轮和新的 key，
                // 用户看到提示再点一次，确认的就是现在这个身份。
                let round = violationCounter.withLock { counter in
                    counter += 1
                    return counter
                }
                let latestKey = identity.masterKey()
                violations.withLock { violations in
                    guard violations[userID] != nil else { return }
                    violations[userID]?.round = round
                    violations[userID]?.masterKey = latestKey
                }
                publishViolations()
                throw ChatServiceError.failed(shownKey == nil ? localized("刚核对到对方现在的身份，请再确认一次") : localized("对方的身份刚刚又变了，请再确认一次"))
            }
            do {
                if violation.state == .verificationViolation {
                    try await identity.withdrawVerification()
                } else {
                    try await identity.pin()
                }
            } catch {
                throw ChatServiceError.failed(localized("没确认成，请稍后再试"))
            }
            // 确认期间对方又变了一次（round 变了）：留着新的那次，让用户再确认。
            violations.withLock { violations in
                if violations[userID]?.round == violation.round { violations.removeValue(forKey: userID) }
            }
        }
        publishViolations()
        guard violations.withLock({ $0.isEmpty }) else { return }
        for (id, target) in state.identityBlockedSends() {
            _ = try? await timeline.retrySend(itemId: id, target: target)
        }
        gate.enableIfAllowed(room)
    }

    func messages() -> AsyncStream<[ChatMessage]> {
        state.broadcast.subscribe()
    }

    /// 有了不该有的人、有人换了加密身份还没确认，就不发（最后一道关：界面上挡过了，这里再挡一次，
    /// 异步准备文件期间有人进来也挡得住）。
    private func ensureAllowedToSend() throws {
        if let warning = gate.warning(for: id) { throw ChatServiceError.failed(warning) }
    }

    /// 发文件前：刚回到前台、刚打开聊天时成员还在核对，等它核对完（最多 15 秒），不直接当失败。
    /// 失败的文件会话页就删了，要重新选一遍；从系统分享来的只有这一份。
    private func waitUntilMembersChecked() async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while gate.isChecking(id), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    /// 太长的字服务器不收，排进队列以后重发多少次都一样，还把这个会话后面的消息全堵住（SDK 按顺序发，实测）：
    /// 没排进去就先说，字还留在输入框里。
    private func ensureFits(_ text: String, editing: Bool = false) throws {
        guard !MessageText.fits(text, editing: editing) else { return }
        throw ChatServiceError.failed(editing
            ? localized("改后的文字太长，一条消息放不下（最多约 7500 字）。多出来的另发一条")
            : localized("文字太长，一条消息放不下（最多约 1.5 万字）。分几段发，或者存成文件再发"))
    }

    private func ensureFits(_ text: FormattedText, editing: Bool = false) throws {
        guard !text.isPlain else { return try ensureFits(text.plain, editing: editing) }
        guard !MessageText.fits(text, editing: editing) else { return }
        throw ChatServiceError.failed(localized("文字太长，一条消息放不下。分几段发，或者少用一点格式"))
    }

    private func content(of text: FormattedText) throws -> RoomMessageEventContentWithoutRelation {
        try messageEventContentNew(msgtype: .text(content: TextMessageContent(
            body: text.plain, formatted: text.isPlain ? nil : FormattedBody(format: .html, body: text.html))))
    }

    func send(text: String) async throws {
        try await send(text: FormattedText(text), replyingTo: nil)
    }

    func send(text: FormattedText, replyingTo messageID: String?) async throws {
        try ensureAllowedToSend()
        try ensureFits(text)
        do {
            let content = try content(of: text)
            if let eventID = eventID(for: messageID) {
                _ = try await timeline.sendReply(msg: content, eventId: eventID)
            } else {
                _ = try await timeline.send(msg: content)
            }
        } catch {
            throw ChatServiceError.failed(localized("没发出去，请稍后再试"))
        }
    }

    /// 在回复的那条的事件 ID；还没有服务器给的 ID 就当普通的发。
    private func eventID(for messageID: String?) -> String? {
        guard let messageID, case .eventId(let eventID) = state.sendID(for: messageID) else { return nil }
        return eventID
    }

    func send(location: SharedLocation, accuracy: Double?, replyingTo messageID: String?) async throws {
        try ensureAllowedToSend()
        let geoURI = location.geoURI(accuracy: accuracy)
        do {
            // 正文给不认位置的客户端看。
            try await timeline.sendLocation(
                body: "\(location.title ?? "位置") \(geoURI)", // l10n: 不翻
                geoUri: geoURI, description: location.title, zoomLevel: nil, assetType: .sender,
                repliedToEventId: eventID(for: messageID))
        } catch {
            throw ChatServiceError.failed(localized("位置没发出去，请稍后再试"))
        }
    }

    func send(poll: PollDraft) async throws {
        try ensureAllowedToSend()
        guard poll.canSend, poll.fits else { throw ChatServiceError.failed(localized("投票没发出去，请稍后再试")) }
        let options = poll.cleanOptions
        do {
            try await timeline.createPoll(
                question: poll.cleanQuestion, answers: options,
                maxSelections: poll.allowsMultiple ? UInt8(clamping: options.count) : 1, pollKind: .disclosed)
        } catch {
            throw ChatServiceError.failed(localized("投票没发出去，请稍后再试"))
        }
    }

    /// 不进发送队列，直接发、等服务器回话。投票的回应、结束发不出去时（对方换了加密身份、服务器拒收），在队列里会一直
    /// 堵着后面的消息，而它们不是时间线里的一条，SDK 没有重试、取消它们的口子（`SendTarget`）。
    /// 队列那道“人不对、身份没确认就停”的关管不到这里，自己等它放行再发。
    private func sendDirectly(_ type: String, _ content: String) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !gate.isAllowed(id) {
            try ensureAllowedToSend()
            guard ContinuousClock.now < deadline else { throw ChatServiceError.failed(localized("正在核对聊天里的成员，请稍后再试")) }
            try await Task.sleep(for: .milliseconds(200))
        }
        _ = try await room.sendRaw(eventType: type, content: content,
                                   requestConfigOverride: RequestConfigOverride(retryLimit: 1, timeout: 15_000))
    }

    func vote(messageID: String, optionIDs: [String]) async throws {
        try ensureAllowedToSend()
        guard let eventID = eventID(for: messageID) else { throw ChatServiceError.failed(localized("没投上，请稍后再试")) }
        do {
            try await sendDirectly("org.matrix.msc3381.poll.response", try PollEvents.response(to: eventID, answers: optionIDs))
        } catch let error as ChatServiceError {
            throw error
        } catch {
            throw ChatServiceError.failed(localized("没投上，请稍后再试"))
        }
    }

    func endPoll(messageID: String) async throws {
        try ensureAllowedToSend()
        guard let eventID = eventID(for: messageID) else { throw ChatServiceError.failed(localized("没能结束投票，请稍后再试")) }
        do {
            try await sendDirectly("org.matrix.msc3381.poll.end", try PollEvents.end(of: eventID))
        } catch let error as ChatServiceError {
            throw error
        } catch {
            throw ChatServiceError.failed(localized("没能结束投票，请稍后再试"))
        }
    }

    func edit(messageID: String, text: FormattedText) async throws {
        try ensureAllowedToSend()
        try ensureFits(text, editing: true)
        // 找不到也要说：静默返回的话界面当作改好了，改的字就丢了。
        guard let id = state.sendID(for: messageID) else { throw ChatServiceError.failed(localized("没改成，请稍后再试")) }
        do {
            try await timeline.edit(eventOrTransactionId: id, newContent: .roomMessage(content: try content(of: text)))
        } catch {
            throw ChatServiceError.failed(localized("没改成，请稍后再试"))
        }
    }

    func retryEdit(messageID: String, text: FormattedText?) async throws {
        try ensureAllowedToSend()
        guard let id = state.sendID(for: messageID) else { throw ChatServiceError.failed(localized("没改成，请稍后再试")) }
        guard let text else {
            do {
                // 不可恢复的失败停在队列里，要 retrySend 解开；可恢复的（断网）等会话的发送重新打开。
                _ = try await timeline.retrySend(itemId: id, target: .edit)
                gate.enableIfAllowed(room)
            } catch {
                throw ChatServiceError.failed(localized("没改成，请稍后再试"))
            }
            return
        }
        // 先扔掉卡住的那次修改（已经发出去了就返回 false，不要紧），再按新的字改。新的没改成，后面排着的消息也照样接着发。
        _ = try? await timeline.abortSend(itemId: id, target: .edit)
        defer { gate.enableIfAllowed(room) }
        try await edit(messageID: messageID, text: text)
    }

    func toggleReaction(_ key: String, messageID: String) async throws {
        try ensureAllowedToSend()
        guard let id = state.sendID(for: messageID) else { throw ChatServiceError.failed(localized("没点上，请稍后再试")) }
        do {
            _ = try await timeline.toggleReaction(itemId: id, key: key)
        } catch {
            throw ChatServiceError.failed(localized("没点上，请稍后再试"))
        }
    }

    func redact(messageID: String) async throws {
        guard let id = state.sendID(for: messageID) else { throw ChatServiceError.failed(localized("没能撤回，请稍后再试")) }
        do {
            try await timeline.redactEvent(eventOrTransactionId: id, reason: nil)
        } catch {
            throw ChatServiceError.failed(localized("没能撤回，请稍后再试"))
        }
    }

    func report(messageID: String, reason: String) async throws {
        guard case .eventId(let eventID) = state.sendID(for: messageID) else {
            throw ChatServiceError.failed(localized("这条消息还没发到服务器，不能举报"))
        }
        do {
            try await room.reportContent(eventId: eventID, reason: reason)
        } catch {
            throw ChatServiceError.failed(localized("没能举报，请稍后再试"))
        }
    }

    func retrySend(messageID: String) async throws {
        try ensureAllowedToSend()
        guard let id = state.sendID(for: messageID) else { return }
        do {
            // 不可恢复的失败要 retrySend 解开；断网这类可恢复的，SDK 停的是整个会话的发送，要重新打开。
            _ = try await timeline.retrySend(itemId: id, target: .event)
            // 等重发的时候可能有人进来、成员检查停了队列：交给 gate 判断，不无条件打开。
            gate.enableIfAllowed(room)
        } catch {
            throw ChatServiceError.failed(localized("没能重发，请稍后再试"))
        }
    }

    func discardUnsent(messageID: String) async throws {
        guard let id = state.sendID(for: messageID) else { return }
        let aborted: Bool
        do {
            aborted = try await timeline.abortSend(itemId: id, target: .event)
            // 删掉的是断网这类可恢复的失败时，SDK 停掉的会话发送不会自己打开，后面的消息会一直排着。
            // 人数不对、还没核对完、断线后还没收到新数据的都不打开。
            gate.enableIfAllowed(room)
        } catch {
            throw ChatServiceError.failed(localized("没删掉，请稍后再试"))
        }
        // SDK 说没东西可撤：这期间已经发出去了。不报的话界面以为取消成功了（#118）。
        if !aborted { throw ChatServiceError.alreadySent }
    }

    /// 原文件照原样交给 SDK（它加密后上传），不转码、不压缩。
    func uploadLimit() async -> Int64? {
        (try? await client.getMaxMediaUploadSize()).map { Int64(clamping: $0) }
    }

    func send(file: OutgoingFile, replyingTo messageID: String?) async throws {
        try await waitUntilMembersChecked()
        try ensureAllowedToSend()
        // 和文字回复一样：原消息还没有服务器给的 ID 就当普通的发。
        let repliedEventID = eventID(for: messageID)
        if let size = file.size, let limit = try? await client.getMaxMediaUploadSize(), UInt64(max(0, size)) > limit {
            throw ChatServiceError.failed(
                localized("这个文件 \(FileSize.string(bytes: size))，超过了服务器 \(FileSize.string(bytes: Int64(limit))) 的上限，发不了。"))
        }
        // 实况照片：先把配对的视频加密传上去，照片消息里带上它（见 LivePhotoContent）。
        var extraContent: String?
        if file.kind == .image, let video = file.livePhotoVideo {
            extraContent = try await uploadLivePhotoVideo(video, photoName: file.filename)
        }
        // 传实况视频的时候可能有人进来了：交给 SDK 前再看一次。
        try ensureAllowedToSend()
        let params = UploadParameters(
            source: .file(filename: file.url.path(percentEncoded: false)),
            caption: nil, formattedCaption: nil, mentions: nil, inReplyTo: repliedEventID, extraContentJson: extraContent
        )
        let size = file.size.map { UInt64(max(0, $0)) }
        let width = file.width.map { UInt64(max(0, $0)) }
        let height = file.height.map { UInt64(max(0, $0)) }
        // 预览小图：SDK 和原文件一起加密上传，写进消息的 thumbnail_file。做不出来就不带，照样发。
        let thumbnail = await MediaThumbnail.make(for: file)
        let thumbnailSource = thumbnail.map { UploadSource.data(bytes: $0.data, filename: "thumbnail.jpg") }
        let thumbnailInfo = thumbnail.map {
            ThumbnailInfo(height: UInt64($0.height), width: UInt64($0.width),
                          mimetype: MediaThumbnail.mimeType, size: UInt64($0.data.count))
        }
        // 会话页关了、用户取消了（#186）：还没交给 SDK 就不交。交出去以后归它的发送队列管，照常发。
        try Task.checkCancellation()
        do {
            let handle: SendAttachmentJoinHandle
            switch file.kind {
            case .image:
                handle = try timeline.sendImage(params: params, thumbnailSource: thumbnailSource, imageInfo: ImageInfo(
                    height: height, width: width, mimetype: file.mimeType, size: size,
                    thumbnailInfo: thumbnailInfo, thumbnailSource: nil, blurhash: nil, isAnimated: nil))
            case .video:
                handle = try timeline.sendVideo(params: params, thumbnailSource: thumbnailSource, videoInfo: VideoInfo(
                    duration: file.duration, height: height, width: width, mimetype: file.mimeType, size: size,
                    thumbnailInfo: thumbnailInfo, thumbnailSource: nil, blurhash: nil, circle: false))
            case .audio:
                let info = AudioInfo(duration: file.duration, size: size, mimetype: file.mimeType)
                handle = if let waveform = file.waveform {
                    try timeline.sendVoiceMessage(params: params, audioInfo: info, waveform: waveform)
                } else {
                    try timeline.sendAudio(params: params, audioInfo: info)
                }
            case .file:
                handle = try timeline.sendFile(params: params, fileInfo: FileInfo(
                    mimetype: file.mimeType, size: size, thumbnailInfo: nil, thumbnailSource: nil))
            }
            try await handle.join()
        } catch {
            throw ChatServiceError.failed(localized("“\(file.filename)”没发出去，请稍后再试"))
        }
    }

    /// 实况照片的视频自己加密再上传（SDK 的 uploadMedia 不加密），消息里带上它的密钥。
    /// 边读边加密写进账号缓存目录下的临时文件，再从文件流式上传，不整段读进内存（#118）。
    ///
    /// 已知的限制：视频要在照片交给 SDK 发送队列之前传上去（照片消息里要写它的地址），所以不走发送队列：
    /// 断网时这一步直接失败、整条不发（界面提示没发出去），不会排着等网。照片后来发失败、用户删了那条，
    /// 视频留在服务器上（加密的，服务器看不了），客户端没有删自己上传文件的接口。
    private func uploadLivePhotoVideo(_ url: URL, photoName: String) async throws -> String {
        // 视频单独一个上传，也要看服务器的上限。
        if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
           let limit = try? await client.getMaxMediaUploadSize(), UInt64(size) > limit {
            throw ChatServiceError.failed(
                localized("“\(photoName)”的实况视频 \(FileSize.string(bytes: Int64(size)))，超过了服务器 \(FileSize.string(bytes: Int64(limit))) 的上限。"))
        }
        let temp = cache.appending(path: "MediaTemp", directoryHint: .isDirectory)
        let encrypted = temp.appending(path: "\(UUID().uuidString).live")
        defer { try? FileManager.default.removeItem(at: encrypted) }
        do {
            // 退出登录时账号目录已经删了：不再建回来（和下载一样在锁里建）。
            try files.gate.write { try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true) }
            let keys = try await Task.detached(priority: .userInitiated) {
                try EncryptedMedia.encryptFile(url, to: encrypted)
            }.value
            let mxc = try await uploadEncryptedFile(encrypted)
            return try LivePhotoContent.extraContentJSON(video: keys, url: mxc, mimeType: "video/quicktime")
        } catch {
            throw ChatServiceError.failed(localized("“\(photoName)”的实况视频没传上去，请稍后再试"))
        }
    }

    /// 从文件流式上传（`POST /_matrix/media/v3/upload`），返回 mxc 地址。
    /// 令牌过期（401，扫码登录的令牌会过期，SDK 只在自己的请求被拒时才换新的）就退回 SDK 的上传：
    /// 它会换令牌，代价是密文要整段交给它（内存映射读，不额外拷一份到 Swift 这边）。
    private func uploadEncryptedFile(_ file: URL) async throws -> String {
        if let session = try? client.session(), let base = URL(string: session.homeserverUrl) {
            var request = URLRequest(url: base.appending(path: "_matrix/media/v3/upload"))
            request.httpMethod = "POST"
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
            request.timeoutInterval = 600
            let (data, response) = try await URLSession.shared.upload(for: request, fromFile: file)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200,
               let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let uri = body["content_uri"] as? String, uri.hasPrefix("mxc://") {
                return uri
            }
            guard status == 401 else { throw ChatServiceError.failed(localized("上传失败（\(status)）")) }
        }
        let data = try Data(contentsOf: file, options: .alwaysMapped)
        return try await client.uploadMedia(mimeType: "application/octet-stream", data: data, progressWatcher: nil)
    }

    /// 落盘、取消、作废怎么处理见 `AttachmentDownloader`。
    func download(_ attachment: Attachment, progress: (@Sendable (Double) -> Void)?) async throws -> URL {
        try await AttachmentDownloader(cache: cache, files: files).download(attachment) { [client] tempDir in
            try await client.getMediaFile(
                mediaSource: try MediaSource.fromJson(json: attachment.source), filename: attachment.filename,
                mimeType: attachment.mimeType ?? "application/octet-stream",
                // 不进 SDK 的媒体缓存：下好的文件就放在 Downloads 里，存两份白占空间。
                useCache: false, tempDir: tempDir,
                progressWatcher: progress.map { DownloadProgress(expectedSize: attachment.size, report: $0) })
        }
    }

    func imageData(for attachment: Attachment) async throws -> Data {
        // 没有预览小图的视频：原视频不是图片，也可能很大，不下。
        guard attachment.hasImagePreview else { throw ChatServiceError.failed(localized("图片没加载出来")) }
        do {
            let source = try MediaSource.fromJson(json: attachment.thumbnailSource ?? attachment.source)
            return try await client.getMediaContent(mediaSource: source, progressWatcher: nil)
        } catch {
            throw ChatServiceError.failed(localized("图片没加载出来"))
        }
    }

    func loadOlder() async throws -> Bool {
        do {
            return try await timeline.paginateBackwards(numEvents: 40)
        } catch {
            throw ChatServiceError.failed(localized("没能加载更早的消息"))
        }
    }

    func markAsRead(publicly: Bool) async -> Bool {
        do {
            try await timeline.markAsRead(receiptType: publicly ? .read : .readPrivate)
            return true
        } catch {
            return false
        }
    }

    func close() {
        handle.withLock { handle in
            handle?.cancel()
            handle = nil
        }
        identitySubscription.withLock { task in
            task?.cancel()
            task = nil
        }
        identityHandle.withLock { handle in
            handle?.cancel()
            handle = nil
        }
        if gatesIdentity { gate.setIdentity(room, instance: identityInstance, nil) }
    }

    /// 聊天服务退到后台放开了 Client：停掉订阅，结束消息流和身份变化流，界面回到前台重新打开。
    func detach() {
        close()
        state.broadcast.finish()
        identityBroadcast.finish()
    }

    deinit {
        close()
    }
}

struct WeakChat {
    weak var value: MatrixChatRoom?
}

/// 时间线的增量回调：在 SDK 的线程上按顺序来，记下整份条目，换算成消息推出去。
private final class TimelineState: TimelineListener {
    let broadcast = Broadcast<[ChatMessage]>()
    /// 自己的用户 ID：认出哪些表情回应是自己点的。
    let ownUserID: String

    private let ids: MessageIDs

    init(ownUserID: String, ids: MessageIDs) {
        self.ownUserID = ownUserID
        self.ids = ids
        snapshot = Mutex(Snapshot(ids: TimelineIDs(shared: ids, prefix: UUID().uuidString)))
    }

    /// SDK 的条目和换算好的消息，下标一一对应（日期分隔这类不是消息的条目在 `messages` 里是 nil）。
    private struct Snapshot {
        var items: [TimelineItem] = []
        var messages: [ChatMessage?] = []
        var ids: TimelineIDs
    }
    private let snapshot: Mutex<Snapshot>

    /// 只换算这次新来、被替换的条目（`ListDiff.map`），原有的直接沿用。原来每次增量（上传进度、
    /// 已读回执、解密完成）都把整份时间线重新换算一遍，每条都要过几次 SDK 调用（Codex 优化审查）。
    func onUpdate(diff: [TimelineDiff]) {
        let messages = snapshot.withLock { snapshot in
            let diffs = diff.map { ListDiff<TimelineItem>($0) }
            snapshot.items.apply(diffs)
            let changes = diffs.map { $0.map { MessageMapping.message(from: $0, ownUserID: ownUserID, ids: &snapshot.ids) } }
            snapshot.messages.apply(changes)
            return snapshot.messages.compactMap { $0 }
        }
        broadcast.send(messages)
    }

    /// 因为对方身份变了没发出去的消息、修改和表情回应（确认后自动重发）。
    /// 哪一样漏了，它都会一直堵着这个会话后面的消息，修改和表情回应在界面上还没有“重发”可点。
    func identityBlockedSends() -> [(EventOrTransactionId, SendTarget)] {
        func isBlocked(_ sendState: EventSendState?) -> Bool {
            if case .some(.sendingFailed(.identityViolations(_), _)) = sendState { true } else { false }
        }
        return snapshot.withLock { snapshot in
            snapshot.items.flatMap { item -> [(EventOrTransactionId, SendTarget)] in
                guard let event = item.asEvent() else { return [] }
                var targets: [SendTarget] = []
                if isBlocked(event.localSendState) { targets.append(.event) }
                if isBlocked(event.editSendState) { targets.append(.edit) }
                for reaction in event.reactions where reaction.senders.contains(where: { isBlocked($0.sendState) }) {
                    targets.append(.reaction(key: reaction.key))
                }
                return targets.map { (event.eventOrTransactionId, $0) }
            }
        }
    }

    /// 对一条消息做什么（回复、改、撤回、重发……）都要用 SDK 的事件 / 事务 ID。
    /// 重建时间线后还没翻到的那条也认得：按以前记下的事件 ID。
    func sendID(for messageID: String) -> EventOrTransactionId? {
        let loaded = snapshot.withLock { snapshot in
            snapshot.messages.firstIndex { $0?.id == messageID }.flatMap { snapshot.items[$0].asEvent()?.eventOrTransactionId }
        }
        return loaded ?? ids.eventID(for: messageID).map { .eventId(eventId: $0) }
    }
}

/// 投票的回应、结束两种事件的内容（MSC3381）。
enum PollEvents {
    static func response(to pollID: String, answers: [String]) throws -> String {
        try json(["org.matrix.msc3381.poll.response": ["answers": answers]], pollID: pollID)
    }

    static func end(of pollID: String) throws -> String {
        try json(["org.matrix.msc3381.poll.end": [String: String](), "org.matrix.msc1767.text": "投票结束了"], pollID: pollID) // l10n: 不翻
    }

    private static func json(_ content: [String: Any], pollID: String) throws -> String {
        var content = content
        content["m.relates_to"] = ["rel_type": "m.reference", "event_id": pollID]
        return String(decoding: try JSONSerialization.data(withJSONObject: content, options: .sortedKeys), as: UTF8.self)
    }
}

// MARK: - SDK 类型换算

enum MessageMapping {
    static func date(_ timestamp: Timestamp) -> Date {
        Date(timeIntervalSince1970: Double(timestamp) / 1000)
    }

    static func message(from item: TimelineItem, ownUserID: String, ids: inout TimelineIDs) -> ChatMessage? {
        guard let event = item.asEvent(), var kind = kind(of: event.content, ownUserID: ownUserID) else { return nil }
        // 图片消息看看是不是实况照片（自己刚发、还没回到服务器的本地回显读不到原始 JSON，先当静态图）。
        if case .attachment(var attachment) = kind, attachment.kind == .image,
           let json = event.lazyProvider.latestJson(), json.contains(LivePhotoContent.key) {
            attachment.livePhotoVideo = LivePhotoContent.video(inEventJSON: json)
            kind = .attachment(attachment)
        }
        if case .call(var record) = kind, record.outcome == .answered, let json = event.lazyProvider.latestJson() {
            record.duration = CallRecord.duration(inEventJSON: json)
            kind = .call(record)
        }
        let sendState: ChatMessage.SendState = switch event.localSendState {
        case nil, .some(.sent): .sent
        case .some(.notSentYet(let progress)): .sending(progress: progress.map(fraction))
        case .some(.sendingFailed(let error, _)): .failed(reason: reason(error), canRetry: canRetry(error))
        }
        var eventID: String?
        if case .eventId(let id) = event.eventOrTransactionId { eventID = id }
        var message = ChatMessage(
            id: ids.id(uniqueID: item.uniqueId().id, eventID: eventID),
            senderID: event.sender,
            senderName: name(of: event.sender, profile: event.senderProfile),
            isOwn: event.isOwn,
            kind: kind,
            date: date(event.timestamp),
            sendState: sendState,
            replyTo: reply(of: event.content),
            isOnServer: eventID != nil
        )
        if case .msgLike(let like) = event.content, case .message(let content) = like.kind {
            message.isEdited = content.isEdited
            // 改的那次是排进队列再发的，edit() 返回时还没到服务器；后来失败的只记在这里（Codex 审查）。
            if case .sendingFailed = event.editSendState { message.editFailed = true }
            // 只改文字（附件的说明 Beam 还不发）。
            if case .text(let text) = content.msgType {
                message.canEdit = event.isOwn && event.isEditable
                message.formatted = formatted(text)
            }
        }
        // 读回执：每个人挂在他读到的最新一条上（主时间线默认就跟踪，见 `room.timeline()`）；自己的不算。
        message.readBy = Set(event.readReceipts.keys.filter { $0 != ownUserID })
        message.reactions = event.reactions.compactMap { reaction in
            guard !reaction.senders.isEmpty else { return nil }
            return ChatMessage.Reaction(key: reaction.key, count: reaction.senders.count,
                                        includesMe: reaction.senders.contains { $0.senderId == ownUserID })
        }
        return message
    }

    /// 回复的那条：发的人和一行预览；原消息还没加载出来时先写“原消息”。
    static func reply(of content: TimelineItemContent) -> ChatMessage.Reply? {
        guard case .msgLike(let like) = content, let details = like.inReplyTo else { return nil }
        if case .ready(let replied, let sender, let profile, _, _) = details.event() {
            return ChatMessage.Reply(
                senderName: name(of: sender, profile: profile),
                preview: kind(of: replied).map { ChatMessage.preview(of: $0) } ?? localized("消息"))
        }
        return ChatMessage.Reply(senderName: "", preview: localized("原消息"))
    }

    /// 聊天里的身份验证请求（`m.key.verification.request`），正文是给不支持的客户端看的英文说明。
    static let verificationRequestMsgType = "m.key.verification.request"

    /// 只认消息类的事件；进群退群、改名这些状态事件现在不显示。
    /// 撤回的显示“消息已撤回”，贴纸这些显示一行说明，不然会出现“有未读、点进去什么都没有”。
    /// `ownUserID` 用来认投票里哪一项是自己选的；回复预览用不到，不传。
    static func kind(of content: TimelineItemContent, ownUserID: String = "") -> ChatMessage.Kind? {
        guard case .msgLike(let like) = content else { return nil }
        switch like.kind {
        case .message(let message):
            switch message.msgType {
            case .text(let text): return .text(text.body)
            case .image(let image):
                return .attachment(Attachment(
                    kind: .image, filename: image.filename, mimeType: image.info?.mimetype, size: int64(image.info?.size),
                    width: int(image.info?.width), height: int(image.info?.height), source: image.source.toJson(),
                    thumbnailSource: image.info?.thumbnailSource?.toJson()))
            case .video(let video):
                return .attachment(Attachment(
                    kind: .video, filename: video.filename, mimeType: video.info?.mimetype, size: int64(video.info?.size),
                    width: int(video.info?.width), height: int(video.info?.height), duration: video.info?.duration,
                    source: video.source.toJson(), thumbnailSource: video.info?.thumbnailSource?.toJson()))
            case .audio(let audio):
                return .attachment(Attachment(
                    kind: .audio, filename: audio.filename, mimeType: audio.info?.mimetype, size: int64(audio.info?.size),
                    duration: audio.info?.duration ?? audio.audio?.duration, source: audio.source.toJson(),
                    waveform: waveform(audio)))
            case .file(let file):
                return .attachment(Attachment(
                    kind: .file, filename: file.filename, mimeType: file.info?.mimetype, size: int64(file.info?.size),
                    source: file.source.toJson()))
            case .location(let location):
                // 别的客户端分享的位置：读出坐标画成位置卡片；读不出就照旧显示原文。
                if let shared = SharedLocation(geoURI: location.geoUri, title: location.description) {
                    return .location(shared)
                }
                return .text(message.body)
            case .other(let msgtype, _) where msgtype == verificationRequestMsgType:
                // 身份验证请求（验证对方时 SDK 发进私聊的）：验证有自己的界面，不在聊天里显示那句英文的兼容说明。
                return nil
            case .other(let msgtype, _):
                return CallRecord(msgtype: msgtype).map { .call($0) } ?? .text(message.body)
            default: return .text(message.body)
            }
        case .unableToDecrypt:
            return .undecryptable
        case .redacted:
            return .redacted
        case .sticker(let body, _, _):
            return .unsupported(body.isEmpty ? localized("贴纸") : localized("贴纸 \(body)"),
                                report: body.isEmpty ? "贴纸" : "贴纸 \(body)") // l10n: 不翻
        case .poll(let question, let kind, let maxSelections, let answers, let votes, let endTime, _):
            return .poll(Poll(
                question: question, answers: answers.map { (id: $0.id, text: $0.text) }, votes: votes, ownUserID: ownUserID,
                maxSelections: Int(clamping: maxSelections), showsResultsEarly: kind == .disclosed, isEnded: endTime != nil))
        case .liveLocation:
            return .unsupported(localized("实时位置"),
                                report: "实时位置") // l10n: 不翻
        case .other:
            return nil
        }
    }

    /// 带格式的字；没有 HTML、读不出来、读出来没有一点格式的都是 nil，照纯文字显示。
    static func formatted(_ text: TextMessageContent) -> FormattedText? {
        guard let body = text.formatted, case .html = body.format,
              let formatted = FormattedText(html: body.body), !formatted.isPlain else { return nil }
        return formatted
    }

    /// 语音消息的波形换成 0…1（协议里是 0…1024，有的客户端写得更大）；普通音频文件是 nil。
    static func waveform(_ audio: AudioMessageContent) -> [Float]? {
        guard audio.voice != nil else { return nil }
        let samples = audio.audio?.waveform ?? []
        let top = Float(max(1024, samples.max() ?? 0))
        return samples.map { Float($0) / top }
    }

    /// 发送失败的原因换成给人看的话。
    static func reason(_ error: QueueWedgeError) -> String {
        switch error {
        case .identityViolations:
            localized("对方的加密身份变了，为了安全先没发。在顶上确认后可以重发")
        case .insecureDevices, .crossVerificationRequired:
            localized("对方的设备有变化，为了安全先没发。确认后可以重发")
        case .expiredAccessToken: localized("登录过期了，重新登录后再重发")
        case .missingMediaContent: localized("要发的文件已经不在了，只能删掉重新选")
        case .invalidMimeType: localized("这个文件类型发不了")
        case .genericApiError where isTooLarge(error): localized("内容太大，服务器收不下，只能删掉")
        case .genericApiError: localized("没发出去，可以重发")
        }
    }

    /// 文件已经不在了、服务器嫌太大：重发也是失败，只给“删除”。
    static func canRetry(_ error: QueueWedgeError) -> Bool {
        if case .missingMediaContent = error { return false }
        if case .invalidMimeType = error { return false }
        return !isTooLarge(error)
    }

    /// 服务器回了 413。SDK 只给一句英文：`the server returned an error: [413 / M_TOO_LARGE] …`，
    /// 前面的反向代理自己拦下的是 `[413] <non-json bytes>`（自己的服务器上常见：nginx 默认只收 1 MB）。
    static func isTooLarge(_ error: QueueWedgeError) -> Bool {
        guard case .genericApiError(let message) = error else { return false }
        return message.contains("[413")
    }

    static func fraction(_ progress: MediaUploadProgress) -> Double {
        let total = progress.progress.total
        guard total > 0 else { return 0 }
        return min(1, Double(progress.progress.current) / Double(total))
    }

    private static func int(_ value: UInt64?) -> Int? {
        value.map { Int(clamping: $0) }
    }

    private static func int64(_ value: UInt64?) -> Int64? {
        value.map { Int64(clamping: $0) }
    }

    static func name(of userID: String, profile: ProfileDetails) -> String {
        if case .ready(let displayName, _, _, _, _) = profile, let displayName, !displayName.isEmpty {
            return displayName
        }
        return MatrixUserID(userID)?.localpart ?? userID
    }
}

extension ListDiff where Element == Room {
    init(_ update: RoomListEntriesUpdate) {
        switch update {
        case .append(let values): self = .append(values)
        case .clear: self = .clear
        case .pushFront(let value): self = .pushFront(value)
        case .pushBack(let value): self = .pushBack(value)
        case .popFront: self = .popFront
        case .popBack: self = .popBack
        case .insert(let index, let value): self = .insert(Int(index), value)
        case .set(let index, let value): self = .set(Int(index), value)
        case .remove(let index): self = .remove(Int(index))
        case .truncate(let length): self = .truncate(Int(length))
        case .reset(let values): self = .reset(values)
        }
    }
}

extension ListDiff where Element == TimelineItem {
    init(_ diff: TimelineDiff) {
        switch diff {
        case .append(let values): self = .append(values)
        case .clear: self = .clear
        case .pushFront(let value): self = .pushFront(value)
        case .pushBack(let value): self = .pushBack(value)
        case .popFront: self = .popFront
        case .popBack: self = .popBack
        case .insert(let index, let value): self = .insert(Int(index), value)
        case .set(let index, let value): self = .set(Int(index), value)
        case .remove(let index): self = .remove(Int(index))
        case .truncate(let length): self = .truncate(Int(length))
        case .reset(let values): self = .reset(values)
        }
    }
}

// MARK: - 回调

/// 下载进度转给界面：SDK 报的是字节数（总数可能是 0），总数不知道时用消息里写的大小。
private final class DownloadProgress: ProgressWatcher {
    let expectedSize: Int64?
    let report: @Sendable (Double) -> Void

    init(expectedSize: Int64?, report: @escaping @Sendable (Double) -> Void) {
        self.expectedSize = expectedSize
        self.report = report
    }

    func transmissionProgress(progress: TransmissionProgress) {
        let total = progress.total > 0 ? Double(progress.total) : Double(expectedSize ?? 0)
        guard total > 0 else { return }
        report(min(Double(progress.current) / total, 1))
    }
}

private final class RoomListListener: RoomListEntriesListener {
    private let continuation: AsyncStream<[RoomListEntriesUpdate]>.Continuation

    init(continuation: AsyncStream<[RoomListEntriesUpdate]>.Continuation) {
        self.continuation = continuation
    }

    func onUpdate(roomEntriesUpdate: [RoomListEntriesUpdate]) {
        continuation.yield(roomEntriesUpdate)
    }
}

private final class ProfileUpdates: ProfileListener {
    private let handler: @Sendable (UserProfile) -> Void

    init(_ handler: @escaping @Sendable (UserProfile) -> Void) {
        self.handler = handler
    }

    func onUpdate(profile: UserProfile) {
        handler(profile)
    }
}

/// 好几个任务抢着回结果，只认第一个。
private final class FirstResult<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?

    init(_ continuation: CheckedContinuation<Value, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: Value) {
        let pending = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(returning: value)
    }
}

/// 人不对的会话（“我的设备”里有了别人、私聊里不止两个人或对方换了人）：
/// 停掉它的发送队列，离线时排着的、正在上传的附件也就发不出去；记下提示给会话界面。
/// 服务一直盯着打开过的这类会话，会话关了也盯，成员恢复了再打开队列。
///
/// 按成员 ID 核对，不只数人数：私聊里原来的人走了、换了一个人进来，人数还是两个。
/// 核对不清（成员列表拿不到）时不让发，宁可晚发也不发错人。
final class MembershipGate: Sendable {
    private struct Watched {
        let room: Room
        /// 每次重新登记（退到后台放开 Client 再重建）换一个新号，旧 Client 晚回来的核对结果不再匹配（Codex 审查）。
        let epoch: Int
        /// 最多几个人：“我的设备” 1，私聊 2。只收紧不放宽（先当私聊登记、后来认出是“我的设备”的要改成 1）。
        var limit: UInt64
        let me: String
        let client: Client
        /// 上次核对时的人数（活跃、已加入、被邀请）和除自己以外的成员（服务器给的 heroes），变了才重新核对。
        /// 只看人数的话，私聊里一个人走、另一个人进来，人数不变就不会重新核对。
        var fingerprint: [String] = []
        /// 第几次核对，晚回来的旧结果不算数。
        var generation = 0
        /// 核对完了（不管结果是什么）。核对完之前不让发，但不在界面上闪一条提醒。
        var verified = false
        /// 本机的成员缓存可能是旧的（重连后会话太多、首批没同步到），要问服务器的 `/members` 才算数。
        /// 问不到就停着重试，不退回本机缓存（#118 第二轮：以前问服务器失败就拿旧缓存放行）。拿到服务器的结果才清掉。
        var needsServer = false
    }

    /// 一个会话窗口看到的加密身份状态。
    enum IdentityStatus: Equatable {
        /// 还没订上身份变化：队列停着，但不拦发送（消息先排着，订上了没问题就发）。
        case pending
        /// 有人换了身份还没确认：队列停着，也不让再发。
        case blocked
        case clear
    }

    private struct State {
        /// 断线后收到过新数据（本机成员列表是新的）。不是新的时，核对结果再好也不开队列。
        var fresh = false
        /// `stopAll` 之后是 false（服务拆了或者启动失败），不再起新的身份订阅；`activate` 再打开。
        var active = true
        /// 会话 → 各方报来的身份状态：每个会话窗口一份，服务自己订的一份（`serviceInstance`），
        /// 没有订阅撑着的记录一份（`heldInstance`）。任何一份不是 clear 就停队列（#118）。
        var identity: [String: [String: IdentityStatus]] = [:]
        /// 服务自己在订身份变化的会话（会话窗口关着也要知道有没有人换了身份），和订阅的任务、句柄。
        var serviceWatching: Set<String> = []
        var serviceTasks: [String: Task<Void, Never>] = [:]
        var serviceHandles: [String: TaskHandle] = [:]
        /// 服务的订阅报来过的、身份不对的人（nil 是还没报过）。
        var serviceViolations: [String: Set<String>] = [:]
        var warnings: [String: String] = [:]
        var broadcasts: [String: Broadcast<String?>] = [:]
        var watched: [String: Watched] = [:]
        var handles: [String: TaskHandle] = [:]
        /// 退到后台放开 Client 时盯着的会话和人数上限：重建后照旧盯（见 `stopAll(retainingLimits:)`）。
        var retainedLimits: [String: UInt64] = [:]
        var nextEpoch = 0
    }

    private let state: Mutex<State>
    /// 开始核对（停队列）和核对完（按结果开队列）在这把锁里一气做完：旧的结果不会在新一轮停掉队列之后又把它打开。
    /// 先拿它再拿 state。
    private let queueLock = Mutex(())
    /// 有人换了身份没确认的会话存在这个文件里（账号的库目录下，随库删）：App 被杀掉重开后照样挡着，
    /// 不会在订上身份变化之前就把离线时排着的消息放出去（#118 第二轮）。nil 是不存（测试）。
    private let heldURL: URL?
    /// 上次写进文件的那份，和写文件这件事在同一把锁里（先拿 queueLock 再拿它，最后拿 state）。
    private let persisted = Mutex<Set<String>>([])

    init(heldStore: URL? = nil) {
        heldURL = heldStore
        let held = heldStore.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        var initial = State()
        for id in held { initial.identity[id] = [Self.heldInstance: .blocked] }
        state = Mutex(initial)
        persisted.withLock { $0 = Set(held) }
    }

    static let checkingText = localized("正在核对这个会话里有谁，稍等一下再发。")
    static let unknownText = localized("还没核对清楚这个会话里有谁，先不让发。连上网会自动再核对。")
    static let myDevicesText = localized("“我的设备”里有了别人，发的东西他们也能看到，先不让发。回到聊天列表重新打开“我的设备”会换一个新的。")
    static let crowdText = localized("这个对话里不止你们两个人了，发的东西其他人也能看到，先不让发。")
    static let aloneText = localized("对方已经不在这个聊天里了，发了也收不到。想接着聊，重新添加好友会开一个新的。")
    static let leftText = localized("你已经不在这个聊天里了，可能是在别的设备上删掉的，发不出去。想接着聊，重新添加好友会开一个新的。")
    static let swappedText = localized("这个对话里的人换了，不是原来那位，先不让发。")
    static let identityText = localized("有人的加密身份变了，先在上面确认是本人再发。")
    /// 没有订阅撑着的“有人没确认”：窗口没确认就关了，或者上次 App 被杀掉前记在文件里的。
    /// 只有窗口核对清楚、或者服务的订阅收到 SDK 明确报“没问题了”才清掉；服务订阅只是等够了时间没收到违规，不清。
    private static let heldInstance = "held"
    /// 服务自己订的身份变化（`watchIdentity`）。
    private static let serviceInstance = "service"

    /// 发送前查：有提醒，或者还没核对完，都不让发。
    func warning(for roomID: String) -> String? {
        state.withLock { state in
            if let warning = state.warnings[roomID] { return warning }
            if let watched = state.watched[roomID], !watched.verified { return Self.checkingText }
            if state.identity[roomID]?.values.contains(.blocked) == true { return Self.identityText }
            return nil
        }
    }

    /// 只是还没核对完（没有别的问题），等一下就有结果。
    /// 现在能不能发（和开不开发送队列同一个条件）。
    func isAllowed(_ roomID: String) -> Bool {
        state.withLock { Self.allowed(roomID, in: $0) }
    }

    func isChecking(_ roomID: String) -> Bool {
        state.withLock { $0.warnings[roomID] == nil && $0.watched[roomID]?.verified == false }
    }

    /// 新订阅的只给自己补一个当前值，不 `send`：拿到 current 和推出去之间核对回来了新结果的话，
    /// `send(current)` 会拿旧的盖掉新的、推给所有窗口（#118）。
    func warnings(for roomID: String) -> AsyncStream<String?> {
        let (broadcast, current) = state.withLock { state -> (Broadcast<String?>, String?) in
            (Self.broadcast(for: roomID, in: &state), state.warnings[roomID])
        }
        return broadcast.subscribe(initial: current)
    }

    /// - Parameter checkNow: false 时只登记、停住队列，不核对，返回要不要补一次核对（调用方随后
    ///   `markFresh` 或 `check`）。
    @discardableResult
    func watch(_ room: Room, limit: UInt64, me: String, client: Client, checkNow: Bool = true) -> Bool {
        let id = room.id()
        enum Registration { case new, tightened, unchanged }
        let registration = state.withLock { state -> Registration in
            guard var watched = state.watched[id] else {
                state.nextEpoch += 1
                state.watched[id] = Watched(room: room, epoch: state.nextEpoch, limit: limit, me: me, client: client)
                return .new
            }
            guard limit < watched.limit else { return .unchanged }
            watched.limit = limit
            state.watched[id] = watched
            return .tightened
        }
        switch registration {
        case .unchanged: return false
        // 限制收紧了（#70）：上次按宽的限制核对的结果作废，先停队列重新核对。
        case .tightened:
            guard checkNow else {
                invalidate(id)
                return true
            }
            verify(id)
            return false
        case .new: break
        }
        // 核对完之前先停住队列（上次离线排着的也先别发）。
        room.enableSendQueue(enable: false)
        if checkNow { verify(id) }
        let handle = room.subscribeToRoomInfoUpdates(listener: RoomInfoUpdates { [weak self] info in
            self?.infoChanged(id, fingerprint: Self.fingerprint(of: info))
        })
        state.withLock { $0.handles[id] = handle }
        return !checkNow
    }

    /// 补核对 `watch(checkNow: false)` 登记下的会话。
    func check(_ ids: [String]) {
        for id in ids { verify(id) }
    }

    /// 放开 Client 前这个会话按几个人盯着（没盯着是 nil）。
    func retainedLimit(_ roomID: String) -> UInt64? {
        state.withLock { $0.retainedLimits[roomID] }
    }

    /// 这个会话盯着没有：盯过的会话即使后来不算私聊了，发送队列也照样交给这里开（不绕过核对）。
    func isWatching(_ roomID: String) -> Bool {
        state.withLock { $0.watched[roomID] != nil }
    }

    /// 断线、出错、退到后台：本机的成员列表可能要过时了，所有盯着的会话先停住队列。
    /// 上次的结果还留着给“发送前查”用（离线时照样能排进队列），收到新数据后 `markFresh` 重新核对才开。
    func markStale() {
        queueLock.withLock { _ in
            let rooms = state.withLock { state -> [Room] in
                state.fresh = false
                return state.watched.values.map(\.room)
            }
            for room in rooms { room.enableSendQueue(enable: false) }
        }
    }

    /// 重连后收到了新数据：每个盯着的会话重新核对一遍，核对完没问题才开（不拿断线前的结果直接放行）。
    /// 先在锁里把所有旧结果作废（包括还没回来的旧核对），再标成“新的”：中间不会有人拿断线前的结果开队列。
    /// - Parameter confirmWithServer: 本机的成员缓存可能还没同步到（会话太多），这一轮直接问服务器。
    func markFresh(confirmWithServer: Bool = false) {
        let started = queueLock.withLock { _ -> [(String, Watched, Int)] in
            let started = state.withLock { state -> [(String, Watched, Int)] in
                var started: [(String, Watched, Int)] = []
                for (id, var watched) in state.watched {
                    watched.generation += 1
                    watched.verified = false
                    if confirmWithServer { watched.needsServer = true }
                    state.watched[id] = watched
                    started.append((id, watched, watched.generation))
                }
                state.fresh = true
                return started
            }
            for (_, watched, _) in started { watched.room.enableSendQueue(enable: false) }
            return started
        }
        for (id, watched, generation) in started {
            runCheck(id, watched, generation: generation, attempt: 0)
        }
    }

    /// 重发、删掉没发出去的消息之后要打开会话的发送（断网这类失败 SDK 会停住整个会话）：
    /// 盯着的会话只有最新一轮核对过、没问题、数据是新的时才开。和核对在同一把锁里。
    func enableIfAllowed(_ room: Room) {
        queueLock.withLock { _ in
            let allowed = state.withLock { Self.allowed(room.id(), in: $0) }
            if allowed { room.enableSendQueue(enable: true) }
        }
    }

    /// 一个会话窗口报来身份状态（`nil` 是窗口关了）。和核对成员在同一把锁里开关队列。
    func setIdentity(_ room: Room, instance: String, _ status: IdentityStatus?) {
        let handOver = queueLock.withLock { _ -> Bool in
            let id = room.id()
            let (allowed, handOver) = state.withLock { state -> (Bool?, Bool) in
                var entries = state.identity[id] ?? [:]
                switch status {
                case nil:
                    let was = entries.removeValue(forKey: instance)
                    let othersOpen = entries.keys.contains { $0 != Self.heldInstance && $0 != Self.serviceInstance }
                    // 最后一个窗口没确认就关了：留一条记录挡住（不然重连时会被当成普通会话打开）。
                    // 还有别的窗口开着就不留：它们订着身份变化，以它们为准（Codex 审查）。
                    if was == .blocked, !othersOpen { entries[Self.heldInstance] = .blocked }
                    state.identity[id] = entries.isEmpty ? nil : entries
                    // 最后一个窗口在没核对完（pending）或者有人没确认（blocked）时关了：交给服务接着订，
                    // 窗口关了队列也不会就这么卡着、或者被当成没问题打开（#118 第二轮）。
                    let handOver = !othersOpen && (was == .pending || was == .blocked)
                    // 别的窗口还开着：关掉的这个可能是最后一个挡着的，按剩下的重新算一次（Codex 审查）。
                    // 没有别的窗口就不动队列（退出登录时关窗口不该把队列打开）。
                    return (othersOpen ? Self.allowed(id, in: state) : nil, handOver)
                case .clear?:
                    entries[instance] = .clear
                    // 窗口订上了、确实没人有问题：没有订阅撑着的记录也作废。
                    entries.removeValue(forKey: Self.heldInstance)
                case let status?:
                    entries[instance] = status
                }
                state.identity[id] = entries
                return (Self.allowed(id, in: state), false)
            }
            if let allowed { room.enableSendQueue(enable: allowed) }
            persistHeld()
            return handOver
        }
        if handOver { watchIdentity(room) }
    }

    /// 这个会话有没有“有人换了身份没确认”的记录（含上次 App 关掉前记下的）。
    func isHeld(_ roomID: String) -> Bool {
        state.withLock { $0.identity[roomID]?.values.contains(.blocked) == true }
    }

    /// 服务自己订这个会话的身份变化（会话窗口没开着时也要知道）：冷启动时有消息排着的加密会话、上次记着
    /// 有人没确认的会话、窗口没核对完就关了的会话。订上并等 SDK 报完当前状态之前，队列停着。
    /// 订阅一直留着，直到服务拆掉（`stopAll`）。已经在订的不重复订。
    func watchIdentity(_ room: Room) {
        let id = room.id()
        let begin = state.withLock { state -> Bool in
            guard state.active else { return false }
            return state.serviceWatching.insert(id).inserted
        }
        guard begin else { return }
        applyService(room, .pending, clearsHeld: false)
        let task = Task { [weak self] in
            var attempt = 0
            while !Task.isCancelled {
                guard let self else { return }
                let handle = try? await room.subscribeToIdentityStatusChanges(listener: IdentityStatusUpdates { [weak self] changes in
                    self?.serviceIdentityChanged(room, changes)
                })
                if let handle {
                    let kept = state.withLock { state -> Bool in
                        guard state.serviceWatching.contains(id), !Task.isCancelled else { return false }
                        state.serviceHandles[id] = handle
                        return true
                    }
                    guard kept else {
                        handle.cancel()
                        return
                    }
                    // 和会话窗口一样（见 MatrixChatRoom.subscribeToIdentityChanges）：没人有问题时 SDK 什么也不推，
                    // 只能等一会儿。等完还没报过就当没问题；有“上次记着”的那条照样挡着，不在这里清。
                    try? await Task.sleep(for: .milliseconds(1500))
                    guard !Task.isCancelled else { return }
                    // 看“报过没有”和改状态在同一把锁里：不然正好这时 SDK 报来违规、先记成 blocked，
                    // 又被这里的 clear 盖掉（Codex 审查 #154）。
                    applyService(room, .clear, clearsHeld: false, unlessReported: true)
                    return
                }
                try? await Task.sleep(for: .seconds(min(60, 2 << min(attempt, 5))))
                attempt += 1
            }
        }
        state.withLock { state in
            if state.serviceWatching.contains(id) { state.serviceTasks[id] = task } else { task.cancel() }
        }
    }

    /// 服务的订阅报来变化：记下谁身份不对，按有没有人不对停开队列。SDK 明确报“没问题了”（有人确认了）
    /// 才清掉没有订阅撑着的那条记录。
    private func serviceIdentityChanged(_ room: Room, _ changes: [IdentityStatusChange]) {
        let id = room.id()
        let violations = state.withLock { state -> Set<String> in
            var set = state.serviceViolations[id] ?? []
            for change in changes {
                switch change.changedTo {
                case .pinViolation, .verificationViolation: set.insert(change.userId)
                case .pinned, .verified: set.remove(change.userId)
                }
            }
            state.serviceViolations[id] = set
            return set
        }
        applyService(room, violations.isEmpty ? .clear : .blocked, clearsHeld: violations.isEmpty)
    }

    /// - Parameter unlessReported: 服务的订阅已经报过（不管报的什么）就不动，以报来的为准。
    private func applyService(_ room: Room, _ status: IdentityStatus, clearsHeld: Bool, unlessReported: Bool = false) {
        queueLock.withLock { _ in
            let id = room.id()
            let allowed = state.withLock { state -> Bool? in
                guard state.serviceWatching.contains(id) else { return nil }
                if unlessReported, state.serviceViolations[id] != nil { return nil }
                var entries = state.identity[id] ?? [:]
                entries[Self.serviceInstance] = status
                if clearsHeld { entries.removeValue(forKey: Self.heldInstance) }
                state.identity[id] = entries
                return Self.allowed(id, in: state)
            }
            if let allowed { room.enableSendQueue(enable: allowed) }
            persistHeld()
        }
    }

    /// 把“有人没确认”的会话写进文件（变了才写）。调用方拿着 queueLock。
    private func persistHeld() {
        guard let heldURL else { return }
        persisted.withLock { last in
            let current = state.withLock { state in
                Set(state.identity.compactMap { $0.value.values.contains(.blocked) ? $0.key : nil })
            }
            guard current != last else { return }
            guard let data = try? JSONEncoder().encode(current.sorted()) else { return }
            try? FileManager.default.createDirectory(
                at: heldURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? data.write(to: heldURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil {
                last = current
            }
        }
    }

    /// 队列能不能开：没人换了身份没确认；盯着的会话还要最新一轮核对过、没问题、数据是新的。
    private static func allowed(_ id: String, in state: State) -> Bool {
        if let entries = state.identity[id], entries.values.contains(where: { $0 != .clear }) { return false }
        guard let watched = state.watched[id] else { return true }
        return state.fresh && watched.verified && state.warnings[id] == nil
    }

    /// 服务拆掉、后台放开 Client、或者启动半途失败：取消所有订阅。“有人没确认”的会话留成没有订阅撑着的记录（文件里也还在），
    /// 启动失败或回到前台重建后用的还是这个 gate，不能把它们当成没问题。
    /// - Parameter retainingLimits: 退到后台放开 Client 时传 true，留下盯着的会话和人数上限（`retainedLimits`），重建后照旧按原来的上限核对。
    func stopAll(retainingLimits: Bool = false) {
        let (handles, tasks) = state.withLock { state -> ([TaskHandle], [Task<Void, Never>]) in
            let handles = Array(state.handles.values) + Array(state.serviceHandles.values)
            let tasks = Array(state.serviceTasks.values)
            var held: [String: [String: IdentityStatus]] = [:]
            for (id, entries) in state.identity where entries.values.contains(.blocked) {
                held[id] = [Self.heldInstance: .blocked]
            }
            if retainingLimits {
                for (id, watched) in state.watched {
                    state.retainedLimits[id] = min(watched.limit, state.retainedLimits[id] ?? watched.limit)
                }
            } else {
                state.retainedLimits = [:]
            }
            state.fresh = false
            state.active = false
            state.handles = [:]
            state.watched = [:]
            state.identity = held
            state.serviceWatching = []
            state.serviceTasks = [:]
            state.serviceHandles = [:]
            state.serviceViolations = [:]
            return (handles, tasks)
        }
        for task in tasks { task.cancel() }
        for handle in handles { handle.cancel() }
    }

    /// 启动（或重试启动）时调：`stopAll` 之后可以再起身份订阅。
    func activate() {
        state.withLock { $0.active = true }
    }

    /// 会话信息一直在变（未读数等），人数、成员变了，或者自己不在里面了才重新核对。
    private func infoChanged(_ id: String, fingerprint: [String]) {
        let changed = state.withLock { state -> Bool in
            guard var watched = state.watched[id], watched.fingerprint != fingerprint else { return false }
            watched.fingerprint = fingerprint
            state.watched[id] = watched
            return true
        }
        if changed { verify(id) }
    }

    /// 自己的状态也算：在别的设备上删掉聊天时，服务器只说“你退出了”，不带新的人数。
    static func fingerprint(of info: RoomInfo) -> [String] {
        [String(describing: info.membership), String(info.activeMembersCount), String(info.joinedMembersCount), String(info.invitedMembersCount)]
            + info.heroes.map(\.userId).sorted()
    }

    /// - Parameter attempt: 第几次重试“核对不清楚”（成员没拉到）。连着网也可能偶尔失败，隔一会儿自己再试几次。
    private func verify(_ id: String, attempt: Int = 0) {
        guard let started = invalidate(id) else { return }
        runCheck(id, started.0, generation: started.1, attempt: attempt)
    }

    /// 上次核对的结果作废、停住队列，返回新一轮的编号（还没开始核对）。
    @discardableResult
    private func invalidate(_ id: String) -> (Watched, Int)? {
        queueLock.withLock { _ -> (Watched, Int)? in
            guard let started = state.withLock({ state -> (Watched, Int)? in
                guard var watched = state.watched[id] else { return nil }
                watched.generation += 1
                // 人变了：上次核对的结果不再算数，核对完之前不让发（发送前查和队列都停住）。
                watched.verified = false
                state.watched[id] = watched
                return (watched, watched.generation)
            }) else { return nil }
            started.0.room.enableSendQueue(enable: false)
            return started
        }
    }

    /// 核对一轮（`generation` 已经在锁里登记好），回来时还是最新一轮才算数。
    private func runCheck(_ id: String, _ watched: Watched, generation: Int, attempt: Int) {
        Task { [weak self] in
            guard let self else { return }
            let text = await Self.check(watched, server: watched.needsServer)
            let broadcast = queueLock.withLock { _ -> Broadcast<String?>? in
                let result = state.withLock { state -> (Broadcast<String?>, Bool)? in
                    guard var current = state.watched[id], current.epoch == watched.epoch, current.generation == generation else { return nil }
                    current.verified = true
                    // 问到了服务器：以后照常先看本机（之后的成员变化同步会带下来）。没问到的（unknownText）留着，重试还问服务器。
                    if watched.needsServer, text != Self.unknownText { current.needsServer = false }
                    state.watched[id] = current
                    state.warnings[id] = text
                    return (Self.broadcast(for: id, in: &state), Self.allowed(id, in: state))
                }
                // 还是最新一轮的结果才动队列；已经有新一轮在核对，就让它停着。数据不是新的也先停着，等 markFresh。
                // 有人换了加密身份还没确认的也停着。
                guard let (broadcast, allowed) = result else { return nil }
                watched.room.enableSendQueue(enable: allowed)
                return broadcast
            }
            guard let broadcast else { return }
            broadcast.send(text)
            // 没核对清楚：5、10、20、40、80 秒后再试（期间人数变了、重连了会另起一轮，这里的就作废）。
            guard text == Self.unknownText, attempt < 5 else { return }
            try? await Task.sleep(for: .seconds(5 << attempt))
            let stillCurrent = state.withLock { $0.watched[id]?.epoch == watched.epoch && $0.watched[id]?.generation == generation }
            if stillCurrent { verify(id, attempt: attempt + 1) }
        }
    }

    /// 核对成员：先看本机记着的成员列表，里面连自己都没有（还没拉过）就问服务器。
    /// `server` 时只认服务器的 `/members`（绕过 SDK 的成员缓存：缓存拉过一次就不会再拉）：问不到就算没核对清楚，
    /// 不退回本机缓存（#118 第二轮：排在后面的私聊离线时多了人，旧缓存人数照样对得上）。
    private static func check(_ watched: Watched, server: Bool = false) async -> String? {
        // 同步已经说了自己不在里面（在别的设备上删掉了、被移出）：不用再问，问了也只会被拒绝。
        switch watched.room.membership() {
        case .left, .banned: return leftText
        case .joined, .invited, .knocked: break
        }
        var result: Set<String>?
        if !server {
            result = await others(in: watched, network: false)
            // 本机的成员列表可能不全（有自己、但少了别人）：和会话报的人数（已加入 + 被邀请）对不上就问服务器。
            if let cached = result, UInt64(cached.count + 1) != watched.room.activeMembersCount() { result = nil }
            if result == nil { result = await others(in: watched, network: true) }
            // 私聊里只剩自己：说“对方不在了”之前问一次服务器。刚建好的聊天，邀请可能还没同步下来。
            if watched.limit > 1, result?.isEmpty == true { result = nil }
        }
        // SDK 拿不到时也直接问一次：分得出是没连上，还是自己已经不在里面（离线期间在别的设备上删掉的，同步不会再提它）。
        if result == nil {
            switch await askServer(watched) {
            case .others(let users): result = users
            case .notMember: return leftText
            case .unknown: break
            }
        }
        guard let others = result else { return unknownText }
        if watched.limit == 1 { return others.isEmpty ? nil : myDevicesText }
        if others.count > 1 { return crowdText }
        // 对方删掉了聊天、拒绝了邀请、注销了：发了没人收，界面却会写“已发送”。
        guard let other = others.first else { return aloneText }
        // 私聊：剩下的那个人得是 m.direct 里记着这个会话的那位。
        let rooms = (try? watched.client.getDmRooms(userId: other)) ?? []
        return rooms.contains { $0.id() == watched.room.id() } ? nil : swappedText
    }

    /// 直接问服务器（`GET /rooms/{id}/members?not_membership=leave`）。
    private static func askServer(_ watched: Watched) async -> ServerMembers {
        guard let session = try? watched.client.session(), let base = URL(string: session.homeserverUrl) else { return .unknown }
        var url = base.appending(path: "_matrix/client/v3/rooms").appending(component: watched.room.id())
            .appending(path: "members")
        url.append(queryItems: [URLQueryItem(name: "not_membership", value: "leave")])
        var request = URLRequest(url: url)
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 15
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode
        else { return .unknown }
        return ServerMembers(status: status, body: data, me: watched.me)
    }

    /// 除了自己以外，已加入或被邀请的人。拿不到、或者列表里没有自己（不完整）时是 nil。
    private static func others(in watched: Watched, network: Bool) async -> Set<String>? {
        let iterator = network ? try? await watched.room.members() : try? await watched.room.membersNoSync()
        guard let iterator else { return nil }
        var others: Set<String> = []
        var sawMe = false
        while let chunk = iterator.nextChunk(chunkSize: 100) {
            for member in chunk where member.membership == .join || member.membership == .invite {
                if member.userId == watched.me { sawMe = true } else { others.insert(member.userId) }
            }
        }
        return sawMe ? others : nil
    }

    private static func broadcast(for roomID: String, in state: inout State) -> Broadcast<String?> {
        if let existing = state.broadcasts[roomID] { return existing }
        let broadcast = Broadcast<String?>()
        state.broadcasts[roomID] = broadcast
        return broadcast
    }
}

/// 服务器对“这个会话里有谁”的回答。
enum ServerMembers: Equatable {
    /// 除了自己以外已加入或被邀请的人。
    case others(Set<String>)
    /// 自己已经不在里面了。
    case notMember
    /// 没问到（断网、令牌过期、服务器出错），过一会儿再问。
    case unknown

    /// 退出后服务器照样给成员列表，只是里面没有自己；退出又忘掉（Beam 删聊天就是这样）之后回 403 `M_FORBIDDEN`。
    /// 两种都在 tuwunel 上核实过（server/tests/protocol.py 的 t_direct_chat）。
    /// 403 要认 errcode：中间的代理也可能回 403，那不算。
    init(status: Int, body: Data, me: String) {
        let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        if status == 403, json?["errcode"] as? String == "M_FORBIDDEN" {
            self = .notMember
            return
        }
        guard status == 200, let chunk = json?["chunk"] as? [[String: Any]] else {
            self = .unknown
            return
        }
        var others: Set<String> = []
        var sawMe = false
        for event in chunk where event["type"] as? String == "m.room.member" {
            guard let user = event["state_key"] as? String,
                  let membership = (event["content"] as? [String: Any])?["membership"] as? String,
                  membership == "join" || membership == "invite"
            else { continue }
            if user == me { sawMe = true } else { others.insert(user) }
        }
        self = sawMe ? .others(others) : .notMember
    }
}

private final class RoomInfoUpdates: RoomInfoListener {
    private let onUpdate: @Sendable (RoomInfo) -> Void

    init(_ onUpdate: @escaping @Sendable (RoomInfo) -> Void) {
        self.onUpdate = onUpdate
    }

    func call(roomInfo: RoomInfo) {
        onUpdate(roomInfo)
    }
}

/// 发送队列的错误只用来让 SDK 把没发完的消息重新排上；每条消息的失败原因在时间线里（EventSendState）。
private final class SendQueueErrors: SendQueueRoomErrorListener {
    func onError(roomId: String, error: ClientError) {}
}

private final class SendQueueTracker: SendQueueRoomUpdateListener {
    private let handler: @Sendable (String, RoomSendQueueUpdate) -> Void

    init(_ handler: @escaping @Sendable (String, RoomSendQueueUpdate) -> Void) {
        self.handler = handler
    }

    func onUpdate(roomId: String, update: RoomSendQueueUpdate) {
        handler(roomId, update)
    }
}

extension ClientBuilder {
    /// 会话委托和跨进程锁（docs/M4.md）。
    ///
    /// 有共享容器（iOS，通知扩展也开这个库）就切多进程模式，主程序的锁名叫 `main`；多进程模式下 SDK 要求
    /// 一定装了会话委托，不然建不出 Client，所以密码登录的会话也装（它没有 refresh token，委托只是原样过一遍）。
    /// 令牌只由主程序刷新，通知扩展不刷新（`disableAutomaticTokenRefresh`）。
    func beamSession(_ delegate: VaultSessionDelegate?) -> ClientBuilder {
        guard let delegate else { return self }
        let builder = setSessionDelegate(sessionDelegate: delegate)
        guard StoreRoots.shared != nil else { return builder }
        return builder.crossProcessLockConfig(crossProcessLockConfig: .multiProcess(holderName: "main"))
    }
}

/// SDK 刷新了扫码登录（OAuth）会话的令牌：经 vault 先改内存再写钥匙串（见 CredentialVault）。
/// 主程序是唯一刷新令牌的进程，内存里的就是最新的，`retrieveSessionFromKeychain` 直接给它。
final class VaultSessionDelegate: ClientSessionDelegate {
    private let vault: CredentialVault
    /// 只在 retrieveSessionFromKeychain 里用（多进程模式下库里的令牌指纹和进程里的对不上时 SDK 才调）。
    let slidingSyncVersion = Mutex<SlidingSyncVersion>(.stable)

    init(_ vault: CredentialVault) {
        self.vault = vault
    }

    func saveSessionInKeychain(session: Session) {
        vault.refreshTokens(
            userID: session.userId, deviceID: session.deviceId,
            accessToken: session.accessToken, refreshToken: session.refreshToken, oauthData: session.oauthData)
    }

    func retrieveSessionFromKeychain(userId: String) throws -> Session {
        guard let credentials = vault.current, credentials.userID == userId else {
            throw ClientError.Generic(msg: "没有这个账号的凭据", details: nil) // l10n: 不翻（给 SDK 的内部错误）
        }
        return Session(
            accessToken: credentials.accessToken,
            refreshToken: credentials.refreshToken,
            userId: credentials.userID,
            deviceId: credentials.deviceID,
            homeserverUrl: credentials.homeserver.absoluteString,
            oauthData: credentials.oauthData,
            slidingSyncVersion: slidingSyncVersion.withLock { $0 }
        )
    }
}

private final class AuthDelegate: ClientDelegate {
    private let onAuthError: @Sendable (Bool) -> Void

    init(_ onAuthError: @escaping @Sendable (Bool) -> Void) {
        self.onAuthError = onAuthError
    }

    func didReceiveAuthError(isSoftLogout: Bool) {
        onAuthError(isSoftLogout)
    }

    func onBackgroundTaskErrorReport(taskName: String, error: BackgroundTaskFailureReason) {}
}

private final class RecoveryListener: RecoveryStateListener {
    private let handler: @Sendable (RecoveryState) -> Void

    init(_ handler: @escaping @Sendable (RecoveryState) -> Void) {
        self.handler = handler
    }

    func onUpdate(status: RecoveryState) {
        handler(status)
    }
}

private final class PushRuleChanges: NotificationSettingsDelegate {
    private let handler: @Sendable () -> Void

    init(_ handler: @escaping @Sendable () -> Void) {
        self.handler = handler
    }

    func settingsDidChange() {
        handler()
    }
}

/// 开启恢复密码时的进度。上游 total 有 bug，界面只说在等，这里不用。
private final class RecoveryProgress: EnableRecoveryProgressListener {
    func onUpdate(status: EnableRecoveryProgress) {}
}

private final class RoomListStateListener: RoomListServiceStateListener {
    private let handler: @Sendable (RoomListServiceState) -> Void

    init(_ handler: @escaping @Sendable (RoomListServiceState) -> Void) {
        self.handler = handler
    }

    func onUpdate(state: RoomListServiceState) {
        handler(state)
    }
}

private final class RoomListLoadingListener: RoomListLoadingStateListener {
    private let handler: @Sendable (RoomListLoadingState) -> Void

    init(_ handler: @escaping @Sendable (RoomListLoadingState) -> Void) {
        self.handler = handler
    }

    func onUpdate(state: RoomListLoadingState) {
        handler(state)
    }
}

private final class SyncStateListener: SyncServiceStateObserver {
    private let handler: @Sendable (SyncServiceState) -> Void

    init(_ handler: @escaping @Sendable (SyncServiceState) -> Void) {
        self.handler = handler
    }

    func onUpdate(state: SyncServiceState) {
        handler(state)
    }
}

/// 一个值推给多个订阅者；新订阅的先拿到最新那份。
/// 会话里有人的加密身份状态变了。
private final class IdentityStatusUpdates: IdentityStatusChangeListener {
    private let handler: @Sendable ([IdentityStatusChange]) -> Void

    init(_ handler: @escaping @Sendable ([IdentityStatusChange]) -> Void) {
        self.handler = handler
    }

    func call(identityStatusChange: [IdentityStatusChange]) {
        handler(identityStatusChange)
    }
}

final class Broadcast<Value: Sendable>: Sendable {
    private struct State {
        var latest: Value?
        var subscribers: [UUID: AsyncStream<Value>.Continuation] = [:]
        var finished = false
    }

    private let state = Mutex(State())

    /// 登记和补发最新值在同一把锁里，`send` 也在锁里推，保证订阅者拿到的顺序和发出的顺序一致
    /// （`yield` 不会阻塞，放在锁里没问题）。
    /// - Parameter initial: 还没推过值时只给这个订阅者的初值（推过就补最新的那个，它更新）。
    func subscribe(initial: Value? = nil) -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream<Value>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        continuation.onTermination = { [weak self] _ in
            _ = self?.state.withLock { $0.subscribers.removeValue(forKey: id) }
        }
        let finished = state.withLock { state in
            guard !state.finished else { return true }
            state.subscribers[id] = continuation
            if let value = state.latest ?? initial { continuation.yield(value) }
            return false
        }
        if finished { continuation.finish() }
        return stream
    }

    func send(_ value: Value) {
        state.withLock { state in
            guard !state.finished else { return }
            state.latest = value
            for continuation in state.subscribers.values { continuation.yield(value) }
        }
    }

    /// 结束所有订阅；之后再订的直接结束。
    func finish() {
        let subscribers = state.withLock { state in
            defer { state.subscribers = [:] }
            state.finished = true
            return Array(state.subscribers.values)
        }
        for continuation in subscribers { continuation.finish() }
    }
}

// MARK: - 本机存储

/// 聊天库放哪：有共享容器（App Group，通知扩展也要开这个库）放共享容器，没有（免签包、Mac）放 App 自己的。
enum StoreRoots {
    typealias Roots = (data: URL, cache: URL)

    static var app: Roots {
        let fileManager = FileManager.default
        return (
            fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appending(path: "Matrix", directoryHint: .isDirectory),
            fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appending(path: "Matrix", directoryHint: .isDirectory)
        )
    }

    static var shared: Roots? {
        SharedContainer.url.map { container in
            let library = container.appending(path: "Library", directoryHint: .isDirectory)
            return (
                library.appending(path: "Application Support/Matrix", directoryHint: .isDirectory),
                library.appending(path: "Caches/Matrix", directoryHint: .isDirectory)
            )
        }
    }

    static var current: Roots { shared ?? app }
    /// 两处都算（挪之前的旧库、没挪成的也要能删）。
    static var all: [Roots] { [app] + (shared.map { [$0] } ?? []) }
}

/// 这个账号 + 设备在本机的 SDK 数据库目录：数据放 Application Support（不进 iCloud 备份），
/// 缓存放 Caches。再记一下服务器用哪种 Sliding Sync。
struct StorePaths: Sendable {
    let data: URL
    let cache: URL
    /// 有共享容器时，以前（没有共享容器的版本）放库的地方。
    private let legacy: StoreRoots.Roots?
    private let versionKey: String

    init(credentials: MatrixCredentials) {
        // 扫码登录的库目录是登录前起的随机名字，随凭据存着；密码登录的按用户 ID + 设备 ID 算。
        self.init(folder: credentials.localStoreFolder)
    }

    init(folder: String) {
        let roots = StoreRoots.current
        data = roots.data.appending(path: folder, directoryHint: .isDirectory)
        cache = roots.cache.appending(path: folder, directoryHint: .isDirectory)
        let app = StoreRoots.app
        legacy = StoreRoots.shared == nil ? nil : (
            app.data.appending(path: folder, directoryHint: .isDirectory),
            app.cache.appending(path: folder, directoryHint: .isDirectory)
        )
        versionKey = "slidingSyncVersion.\(folder)"
    }

    /// 建 Client 之前调：先把旧位置的库挪过来，再建目录。
    func create() throws {
        try moveFromAppContainer()
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: data, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: cache, withIntermediateDirectories: true)
        // 库和缓存（解密后的附件）都不进 iCloud 备份。Caches 本来就不备份，挪进 App Group 容器后也显式标上，
        // 不靠目录位置的约定（第二轮审查）。
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        for url in [data, cache] {
            var url = url
            try? url.setResourceValues(values)
        }
    }

    /// 有人换了加密身份、还没确认的会话 ID（见 MembershipGate）。跟着库一起删。
    var identityHeldURL: URL { data.appending(path: "identity-held-rooms.json") }

    /// 以前的库在 App 自己的容器里：整个目录（数据库、WAL、SHM、my-devices-rooms.json、identity-held-rooms.json）原样挪进共享容器。
    /// 同一个卷上是改名，要么挪成要么没动；数据库没挪成就抛错不建 Client，免得在新地方另起一个空库，
    /// 下次启动再挪。缓存（下载过的附件）挪不成不要紧。只在主程序建 Client 前调，那时没人开着这个库。
    private func moveFromAppContainer() throws {
        guard let legacy else { return }
        try Self.move(legacy.data, to: data)
        try? Self.move(legacy.cache, to: cache)
    }

    private static func move(_ old: URL, to new: URL) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: old.path(percentEncoded: false)) else { return }
        if fileManager.fileExists(atPath: new.path(percentEncoded: false)) {
            // SDK 建 Client 时会自己建目录：新地方只是空目录就删了再挪；里面已经有东西，说明库已经在新地方了，
            // 旧的不动（不删用户数据，账号作废时 MatrixStore.removeAbandoned 两处一起删）。
            let contents = (try? fileManager.contentsOfDirectory(atPath: new.path(percentEncoded: false))) ?? []
            guard contents.isEmpty else { return }
            try fileManager.removeItem(at: new)
        }
        try fileManager.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.moveItem(at: old, to: new)
    }

    /// 当过“我的设备”的会话 ID（见 MatrixChatService.myDevicesHistory）。跟着库一起删。
    private var myDevicesHistoryURL: URL { data.appending(path: "my-devices-rooms.json") }

    func loadMyDevicesHistory() -> Set<String> {
        guard let data = try? Data(contentsOf: myDevicesHistoryURL),
              let ids = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(ids)
    }

    func saveMyDevicesHistory(_ ids: Set<String>) {
        guard let data = try? JSONEncoder().encode(ids.sorted()) else { return }
        try? data.write(to: myDevicesHistoryURL, options: .atomic)
    }

    func remove() {
        for url in [data, cache] + (legacy.map { [$0.data, $0.cache] } ?? []) {
            try? FileManager.default.removeItem(at: url)
        }
        SharedContainer.defaults.removeObject(forKey: versionKey)
    }

    /// 两处（共享容器、App 自己的）都没有这个库了。
    var isRemoved: Bool {
        let fileManager = FileManager.default
        return ([data, cache] + (legacy.map { [$0.data, $0.cache] } ?? []))
            .allSatisfy { !fileManager.fileExists(atPath: $0.path(percentEncoded: false)) }
    }

    var savedSlidingSyncVersion: SlidingSyncVersionBuilder? {
        switch SharedContainer.defaults.string(forKey: versionKey) {
        case "stable": .stable
        case "unstable": .unstable
        default: nil
        }
    }

    func saveSlidingSyncVersion(_ version: SlidingSyncVersion) {
        let name: String? = switch version {
        case .stable: "stable"
        case .unstable: "unstable"
        case .none: nil
        }
        if let name { SharedContainer.defaults.set(name, forKey: versionKey) }
    }
}

/// 删掉一个已经作废的账号留下的本机聊天库（数据库、下载过的附件），见 `AbandonedStores`。
public enum MatrixStore {
    /// 本机现有的所有聊天库目录名（共享容器和 App 自己的，数据和缓存两边 `Matrix/` 下的，合在一起去重）。
    /// 用户放弃了读不出来的钥匙串时用：那份凭据连库目录名都读不出来（扫码登录的是随机名字），
    /// 而这时没有账号在用，本机的库都是它的，全记成待删（#118）。
    public static func allFolders() -> [String] {
        let fileManager = FileManager.default
        let roots = StoreRoots.all.flatMap { [$0.data, $0.cache] }
        var folders = Set<String>()
        for root in roots {
            let names = (try? fileManager.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? []
            folders.formUnion(names.filter { !$0.hasPrefix(".") })
        }
        return folders.sorted()
    }

    /// - Returns: 删干净了（数据库目录和缓存目录都不在了）。没删干净就留着记录，下次启动再删。
    @discardableResult
    public static func removeAbandoned(folder: String) -> Bool {
        guard !folder.isEmpty, folder != ".", folder != "..", !folder.contains("/") else { return true }
        let paths = StorePaths(folder: folder)
        paths.remove()
        return paths.isRemoved
    }
}

extension Room {
    /// 同步的 `enableSendQueue` 第一次碰到某个会话时，SDK 会建它的发送队列并 `tokio::spawn` 后台任务；
    /// 从 Swift 直接调用不在 tokio 运行时里，会 panic 闪退（关掉全局发送后 SDK 不会替我们先建）。
    /// FFI 的 async 方法都在运行时里跑：先订阅一下发送队列把它建出来，马上取消订阅。
    /// 之后对这个会话调 `enableSendQueue` / `isSendQueueEnabled` 才安全。
    ///
    /// - Returns: 上次没发完、还排在队列里的消息有几条。FFI 的 `subscribe_to_send_queue_updates` 在返回之前
    ///   就把它们逐条报成 `NewLocalEvent`（matrix-sdk-ffi room/mod.rs），返回时已经数全了。订不上是 0。
    @discardableResult
    func prepareSendQueue() async -> Int {
        let counter = PendingSendCounter()
        guard let handle = try? await subscribeToSendQueueUpdates(listener: counter) else { return 0 }
        handle.cancel()
        return counter.count
    }
}

/// 只数订阅时报来的排着没发的消息。
private final class PendingSendCounter: SendQueueListener, Sendable {
    private let pending = Mutex(0)
    var count: Int { pending.withLock { $0 } }
    func onUpdate(update: RoomSendQueueUpdate) {
        if case .newLocalEvent = update { pending.withLock { $0 += 1 } }
    }
}
