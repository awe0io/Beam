import BeamCore
import Foundation
import MatrixRustSDK
import Synchronization

/// 通知扩展用：按推送里的房间 ID、事件 ID，在本机开聊天库把这条消息解出来（docs/M4.md“通知扩展”）。
///
/// 只读：不建目录、不挪库、不刷新令牌、不跑同步。库没在共享容器里（主程序还没迁过来、免签包）、
/// 凭据读不到、令牌过期、解不开，都返回 nil，调用方显示“新消息”。
public actor NotificationDecryptor {
    public static let shared = NotificationDecryptor()

    /// 同一个进程里一次只开一个 Client：两条推送同时到时排队，不同时开两份库。
    private var running: Task<DecryptedNotification?, Never>?

    public func notification(roomID: String, eventID: String) async -> DecryptedNotification? {
        let previous = running
        let task = Task<DecryptedNotification?, Never> {
            _ = await previous?.value
            guard StoreRoots.shared != nil else { return nil }
            return await Self.guarded(
                store: KeychainCredentialStore(accessGroup: SharedContainer.groupID),
                removeStore: { MatrixStore.removeAbandoned(folder: $0) },
                decrypt: { await Self.decrypt(roomID: roomID, eventID: eventID, credentials: $0) })
        }
        running = task
        return await task.value
    }

    /// 解的时候主程序可能退出登录、直接删了库目录（SDK 的跨进程锁只管数据库访问，管不了删目录）。
    /// 约定：主程序先清推送记号和凭据再删库；这边解完重读凭据，已经不是这份了就丢掉结果，
    /// 并把自己开库时可能重建出来的目录也删掉，不留没人管的库（#188）。钥匙串一时读不出来不算，不删。
    static func guarded<Result: Sendable>(
        store: any CredentialStore, removeStore: (_ folder: String) -> Void,
        decrypt: (MatrixCredentials) async -> Result?
    ) async -> Result? {
        guard let credentials = try? store.load() else { return nil }
        let result = await decrypt(credentials)
        do {
            guard try store.load()?.localStoreFolder == credentials.localStoreFolder else {
                removeStore(credentials.localStoreFolder)
                return nil
            }
        } catch {
            return nil
        }
        return result
    }

    private static func decrypt(
        roomID: String, eventID: String, credentials: MatrixCredentials
    ) async -> DecryptedNotification? {
        let paths = StorePaths(credentials: credentials)
        // 库还没建（没登录过、主程序还没把旧库挪过来）：不在这里建空库，等主程序。
        guard FileManager.default.fileExists(atPath: paths.data.path(percentEncoded: false)),
              let version = paths.savedSlidingSyncVersion
        else { return nil }
        SDKRuntime.setUp()
        do {
            let client = try await builder(credentials: credentials, paths: paths, version: version).build()
            try await client.restoreSessionWith(
                session: Session(
                    accessToken: credentials.accessToken,
                    refreshToken: credentials.refreshToken,
                    userId: credentials.userID,
                    deviceId: credentials.deviceID,
                    homeserverUrl: credentials.homeserver.absoluteString,
                    oauthData: credentials.oauthData,
                    slidingSyncVersion: client.slidingSyncVersion()
                ),
                // 只载入这一个会话，省内存（扩展只有几十 MB）。
                roomLoadSettings: .one(roomId: roomID)
            )
            let notifications = try await client.notificationClient(processSetup: .multipleProcesses)
            let status = try await notifications.getNotification(roomId: roomID, eventId: eventID)
            guard case .event(let item) = status else { return nil }
            var sender = Self.sender(for: item)
            if sender != nil, let url = avatarURL(for: item) {
                sender?.avatar = await limited(to: avatarTimeout) { await avatar(url, client: client) }
            }
            return DecryptedNotification(text: text(for: item), sender: sender)
        } catch {
            return nil
        }
    }

    private static func builder(
        credentials: MatrixCredentials, paths: StorePaths, version: SlidingSyncVersionBuilder
    ) -> ClientBuilder {
        let dataPath = paths.data.path(percentEncoded: false)
        let cachePath = paths.cache.path(percentEncoded: false)
        let base = if let key = credentials.storeKey {
            ClientBuilder().sqliteStore(config: SqliteStoreBuilder(dataPath: dataPath, cachePath: cachePath).key(key: key))
        } else {
            ClientBuilder().sessionPaths(dataPath: dataPath, cachePath: cachePath)
        }
        return base
            // 和主程序（`main`）共用一个库：多进程锁，必须装会话委托。
            .setSessionDelegate(sessionDelegate: KeychainSessionReader())
            .crossProcessLockConfig(crossProcessLockConfig: .multiProcess(holderName: "nse"))
            // 令牌只由主程序刷新（refresh token 用一次就作废，两个进程都刷会把设备弄掉线）。
            .disableAutomaticTokenRefresh()
            .systemIsMemoryConstrained()
            .homeserverUrl(url: credentials.homeserver.absoluteString)
            .slidingSyncVersionBuilder(versionBuilder: version)
            // 扩展总共大约 30 秒：单个请求 10 秒，最多重试一次。
            .requestConfig(config: RequestConfig(
                retryLimit: 1, timeout: 10_000, maxConcurrentRequests: nil, maxRetryTime: 2_000, readTimeout: 10_000))
    }

    /// 头像最多等这么久：扩展一共大约 30 秒，几条推送还要排队，不能为头像耽误通知。
    private static let avatarTimeout: Duration = .seconds(2)

    /// 尺寸和聊天列表（`MatrixChatService.avatarThumbnail`）一样，多半能命中 SDK 本机的媒体缓存；没有才下。
    /// 服务器不出缩略图时不下原图，扩展内存小。
    private static func avatar(_ url: String, client: Client) async -> Data? {
        guard let source = try? MediaSource.fromUrl(url: url),
              let data = try? await client.getMediaThumbnail(mediaSource: source, width: 192, height: 192, animated: false),
              data.count <= 1 << 20
        else { return nil }
        return data
    }

    /// 等 `work`，到时间还没好就不等了（SDK 的请求取消不掉，晚到的结果直接丢）。
    static func limited<Result: Sendable>(
        to limit: Duration, _ work: @escaping @Sendable () async -> Result?
    ) async -> Result? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Result?, Never>) in
            let once = Once(continuation)
            Task { once.resume(await work()) }
            Task {
                try? await Task.sleep(for: limit)
                once.resume(nil)
            }
        }
    }

    /// 只有消息按通信通知显示；邀请不按。
    private static func sender(for item: NotificationItem) -> NotificationSender? {
        guard case .timeline(let event) = item.event else { return nil }
        let userID = event.senderId()
        let room = item.roomInfo.displayName
        let isDirect = item.roomInfo.isDm || item.roomInfo.isDirect
        return NotificationSender(
            userID: userID,
            name: NotificationText.senderName(
                displayName: item.senderInfo.displayName, userID: userID, isAmbiguous: item.senderInfo.isNameAmbiguous),
            groupName: isDirect || room.isEmpty ? nil : room)
    }

    private static func avatarURL(for item: NotificationItem) -> String? {
        let isDirect = item.roomInfo.isDm || item.roomInfo.isDirect
        return isDirect || item.roomInfo.displayName.isEmpty ? item.senderInfo.avatarUrl : item.roomInfo.avatarUrl
    }

    static func text(for item: NotificationItem) -> NotificationText {
        let room = item.roomInfo.displayName
        let isDirect = item.roomInfo.isDm || item.roomInfo.isDirect
        switch item.event {
        case .invite(let senderID):
            let sender = NotificationText.senderName(
                displayName: item.senderInfo.displayName, userID: senderID, isAmbiguous: item.senderInfo.isNameAmbiguous)
            return .invite(sender: sender, room: room, isDirect: isDirect)
        case .timeline(let event):
            let sender = NotificationText.senderName(
                displayName: item.senderInfo.displayName, userID: event.senderId(),
                isAmbiguous: item.senderInfo.isNameAmbiguous)
            let preview: ChatMessage.Kind? = switch try? event.content() {
            case .messageLike(let content)?: Self.kind(of: content)
            default: nil
            }
            return .message(sender: sender, room: room, isDirect: isDirect, kind: preview)
        }
    }

    /// 通知正文只要一行预览（同聊天列表），附件只取类型和文件名。
    static func kind(of content: MessageLikeEventContent) -> ChatMessage.Kind? {
        switch content {
        case .roomMessage(let messageType, _):
            switch messageType {
            case .text(let text): return .text(text.body)
            case .notice(let notice): return .text(notice.body)
            case .emote(let emote): return .text(emote.body)
            case .image(let image): return attachment(.image, image.filename)
            case .gallery: return attachment(.image, "")
            case .video(let video): return attachment(.video, video.filename)
            case .audio(let audio): return attachment(.audio, audio.filename)
            case .file(let file): return attachment(.file, file.filename)
            case .location(let location):
                return SharedLocation(geoURI: location.geoUri, title: location.description).map { .location($0) }
                    ?? .unsupported(localized("位置"), report: "")
            case .other(let msgtype, _) where msgtype == MessageMapping.verificationRequestMsgType: return nil
            case .other(_, let body): return body.isEmpty ? nil : .text(body)
            }
        case .sticker: return .unsupported(localized("贴纸"), report: "")
        case .poll(let question): return .unsupported(localized("投票 \(question)"), report: "")
        case .roomRedaction: return .redacted
        default: return nil
        }
    }

    private static func attachment(_ kind: ChatMessage.AttachmentKind, _ filename: String) -> ChatMessage.Kind {
        .attachment(Attachment(kind: kind, filename: filename, source: ""))
    }
}

/// 只续一次的 continuation：谁先到用谁。
private final class Once<Value: Sendable>: Sendable {
    private let continuation: Mutex<CheckedContinuation<Value?, Never>?>

    init(_ continuation: CheckedContinuation<Value?, Never>) {
        self.continuation = Mutex(continuation)
    }

    func resume(_ value: Value?) {
        let continuation = continuation.withLock { continuation in
            defer { continuation = nil }
            return continuation
        }
        continuation?.resume(returning: value)
    }
}

/// 扩展里的会话委托：只读。SDK 发现库里的令牌指纹和自己手上的对不上（主程序刷新过）时来问，
/// 每次从共享钥匙串现读；扩展不刷新令牌，不会来存。
private final class KeychainSessionReader: ClientSessionDelegate {
    func retrieveSessionFromKeychain(userId: String) throws -> Session {
        guard let credentials = try? KeychainCredentialStore(accessGroup: SharedContainer.groupID).load(),
              credentials.userID == userId
        else {
            throw ClientError.Generic(msg: "没有这个账号的凭据", details: nil) // l10n: 不翻（给 SDK 的内部错误）
        }
        let version: SlidingSyncVersion = switch StorePaths(credentials: credentials).savedSlidingSyncVersion {
        case .unstable?: .unstable
        default: .stable
        }
        return Session(
            accessToken: credentials.accessToken,
            refreshToken: credentials.refreshToken,
            userId: credentials.userID,
            deviceId: credentials.deviceID,
            homeserverUrl: credentials.homeserver.absoluteString,
            oauthData: credentials.oauthData,
            slidingSyncVersion: version
        )
    }

    func saveSessionInKeychain(session: Session) {}
}

/// SDK 的运行时：扩展内存小，用轻量的（单线程）tokio 运行时，进程里只设一次。
enum SDKRuntime {
    private static let once: Void = {
        try? initPlatform(
            config: TracingConfiguration(
                logLevel: .warn, traceLogPacks: [], extraTargets: [], writeToStdoutOrSystem: false,
                writeToFiles: nil, sentryConfig: nil),
            useLightweightTokioRuntime: true)
    }()

    static func setUp() { once }
}
