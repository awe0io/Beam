import BeamCore
import Foundation
import MatrixRustSDK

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
            let item: NotificationItem
            switch status {
            case .event(let found): item = found
            case .eventNotFound: return nil
            case .eventFilteredOut:
                return await quiet(roomID: roomID, eventID: eventID, client: client, me: credentials.userID)
            case .eventRedacted:
                return await quiet(
                    roomID: roomID, eventID: eventID, client: client, me: credentials.userID,
                    preview: ChatMessage.preview(of: .redacted))
            }
            let room = await roomName(for: item, roomID: roomID, client: client, me: credentials.userID)
            var sender = Self.sender(for: item, room: room)
            if sender != nil, let url = avatarURL(for: item, room: room) {
                sender?.avatar = await cachedAvatar(url, client: client)
            }
            let record = callRecord(of: item)
            // 只有没接到的才算新消息；接过、拒过的安静地记一笔。
            return DecryptedNotification(
                text: text(for: item, room: room), sender: sender,
                isQuiet: record.map { !$0.isMissed(isOwn: false) } ?? false, call: record == nil ? nil : .over)
        } catch {
            return nil
        }
    }

    /// 表情回应、取消回应、改字、核对身份的步骤、撤回了的消息：都不是新消息，但服务器分不出来照样推，iOS 又不让扩展
    /// 静默丢掉。写清是什么、安静地放进通知中心，不冒充“新消息”响一声、点进去什么都没有。
    /// 认不出的返回 nil，照旧写“新消息”：也可能是本机的推送规则旧了（别的设备刚取消静音）、被滤掉的真消息。
    private static func quiet(
        roomID: String, eventID: String, client: Client, me: String, preview: String? = nil
    ) async -> DecryptedNotification? {
        guard let room = try? client.getRoom(roomId: roomID),
              let event = try? await room.loadOrFetchEvent(eventId: eventID)
        else { return nil }
        let ring = callRing(of: { try event.content() })
        guard let preview = preview ?? ring.map({ CallRing.title(isVideo: $0) }) ?? quietPreview(of: { try event.content() }),
              let info = try? await room.roomInfo()
        else { return nil }
        let userID = event.senderId()
        // 拉黑的人不提名字。
        if let blocked = try? await client.accountData(eventType: MatrixChatService.blockedUsersEventType),
           blocked.contains("\"\(userID)\"") { return nil }
        let people = await ChatPeople(of: room, info: info, me: me)
        let person = people.present.first { $0.id == userID } ?? ChatPeople.Person(id: userID, displayName: nil)
        let isDirect = info.isDirect && info.activeMembersCount <= 2
        let name = isDirect ? "" : (info.isUnnamed ? people.title : info.displayName) ?? ""
        var sender = NotificationSender(userID: userID, name: person.name, groupName: name.isEmpty ? nil : name)
        if let url = name.isEmpty ? person.avatarURL : room.avatarUrl() {
            sender.avatar = await cachedAvatar(url, client: client)
        }
        // 群里没有通话；手机离线很久才收到的也不响了。
        let isRinging = ring != nil && isDirect && CallAlert.isRinging(sentAt: MessageMapping.date(event.timestamp()))
        return DecryptedNotification(
            text: .message(sender: person.name, room: name, isDirect: isDirect, preview: preview),
            sender: sender, isQuiet: !isRinging, call: isRinging ? .ringing : nil)
    }

    /// 是不是来电（自定义事件，SDK 只在报错里写类型）；返回是不是视频。
    static func callRing(of load: () throws -> TimelineEventContent) -> Bool? {
        do {
            _ = try load()
            return nil
        } catch ClientError.Generic(let message, _) {
            return CallRing.isVideo(in: message)
        } catch {
            return nil
        }
    }

    private static func callRecord(of item: NotificationItem) -> CallRecord? {
        guard case .timeline(let event) = item.event,
              case .messageLike(.roomMessage(.other(let msgtype, _), _))? = try? event.content() else { return nil }
        return CallRecord(msgtype: msgtype)
    }

    /// 被推送规则滤掉的是什么。取消回应是 Beam 自己的事件，SDK 不认识，只在报错里写了类型。
    static func quietPreview(of load: () throws -> TimelineEventContent) -> String? {
        do {
            guard case .messageLike(let content) = try load() else { return nil }
            switch content {
            case .reactionContent:
                return localized("点了个表情回应")
            case .keyVerificationReady, .keyVerificationStart, .keyVerificationCancel, .keyVerificationAccept,
                 .keyVerificationKey, .keyVerificationMac, .keyVerificationDone:
                return localized("正在和你核对身份")
            case .roomMessage(.text(let text), _) where text.body.hasPrefix("* "):
                // 改字的消息，正文前面按 Matrix 的约定带“* ”。
                return localized("改了一条消息")
            default:
                return nil
            }
        } catch ClientError.Generic(let message, _) where message.contains(reactionRemoveType) {
            return localized("取消了表情回应")
        } catch ClientError.Generic(let message, _) where isPollResponse(message) {
            return localized("投了票")
        } catch ClientError.Generic(let message, _) where isPollEnd(message) {
            return localized("结束了投票")
        } catch {
            return nil
        }
    }

    /// 投票的回应和结束，SDK 也只在报错里写类型（`Unsupported Event Type: …`，写枚举名还是协议里的名字看版本）。
    private static func isPollResponse(_ message: String) -> Bool {
        message.contains("PollResponse") || message.contains("poll.response")
    }

    private static func isPollEnd(_ message: String) -> Bool {
        message.contains("PollEnd") || message.contains("poll.end")
    }

    /// 加密的取消表情回应（docs/ARCHITECTURE.md“加密表情回应的代价”）。
    static let reactionRemoveType = "io.awe0.beam.reaction.remove"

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

    /// 只读 SDK 本机的媒体缓存，不联网：尺寸和聊天列表（`MatrixChatService.avatarThumbnail`）一样，列表里显示过的都有。
    /// 没有就画首字圆。联网下载要限时，超时后请求取消不掉、还占着这份 Client，几条推送叠起来扩展内存不够（Codex 审查）。
    private static func cachedAvatar(_ url: String, client: Client) async -> Data? {
        guard let source = try? MediaSource.fromUrl(url: url),
              let data = try? await client.getCachedMediaThumbnail(
                  mediaSource: source, width: 192, height: 192, animated: false),
              data.count <= 1 << 20
        else { return nil }
        return data
    }

    /// 会话的名字。没填群名的群和聊天列表里一样按成员拼（SDK 算的写死了英文，见 `UnnamedChat`）；还没进的群照 SDK 给的。
    private static func roomName(
        for item: NotificationItem, roomID: String, client: Client, me: String
    ) async -> String {
        guard case .timeline = item.event, !item.roomInfo.isDm, !item.roomInfo.isDirect,
              let room = try? client.getRoom(roomId: roomID), let info = try? await room.roomInfo(), info.isUnnamed
        else { return item.roomInfo.displayName }
        return await ChatPeople(of: room, info: info, me: me).title ?? ""
    }

    /// 只有消息按通信通知显示；邀请不按。
    private static func sender(for item: NotificationItem, room: String) -> NotificationSender? {
        guard case .timeline(let event) = item.event else { return nil }
        let userID = event.senderId()
        let isDirect = item.roomInfo.isDm || item.roomInfo.isDirect
        return NotificationSender(
            userID: userID,
            name: NotificationText.senderName(
                displayName: item.senderInfo.displayName, userID: userID, isAmbiguous: item.senderInfo.isNameAmbiguous),
            groupName: isDirect || room.isEmpty ? nil : room)
    }

    private static func avatarURL(for item: NotificationItem, room: String) -> String? {
        let isDirect = item.roomInfo.isDm || item.roomInfo.isDirect
        return isDirect || room.isEmpty ? item.senderInfo.avatarUrl : item.roomInfo.avatarUrl
    }

    static func text(for item: NotificationItem, room: String) -> NotificationText {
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
            if case .messageLike(.roomMessage(.other(MessageMapping.verificationRequestMsgType, _), _))? = try? event.content() {
                return .message(sender: sender, room: room, isDirect: isDirect, preview: localized("想和你核对身份"))
            }
            // 投票结束按推送规则要提醒，但它不是一条消息，SDK 读不出内容。
            if let ended = pollEndPreview(of: { try event.content() }) {
                return .message(sender: sender, room: room, isDirect: isDirect, preview: ended)
            }
            if let record = callRecord(of: item) {
                return .message(sender: sender, room: room, isDirect: isDirect, preview: record.title(isOwn: false))
            }
            let preview: ChatMessage.Kind? = switch try? event.content() {
            case .messageLike(let content)?: Self.kind(of: content)
            default: nil
            }
            return .message(sender: sender, room: room, isDirect: isDirect, kind: preview)
        }
    }

    static func pollEndPreview(of load: () throws -> TimelineEventContent) -> String? {
        do {
            _ = try load()
            return nil
        } catch ClientError.Generic(let message, _) where isPollEnd(message) {
            return localized("结束了投票")
        } catch {
            return nil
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
            case .audio(let audio): return attachment(.audio, audio.filename, waveform: MessageMapping.waveform(audio))
            case .file(let file): return attachment(.file, file.filename)
            case .location(let location):
                return SharedLocation(geoURI: location.geoUri, title: location.description).map { .location($0) }
                    ?? .unsupported(localized("位置"), report: "")
            case .other(let msgtype, _) where msgtype == MessageMapping.verificationRequestMsgType: return nil
            case .other(_, let body): return body.isEmpty ? nil : .text(body)
            }
        case .sticker: return .unsupported(localized("贴纸"), report: "")
        case .poll(let question): return .poll(Poll(question: question))
        case .roomRedaction: return .redacted
        default: return nil
        }
    }

    private static func attachment(
        _ kind: ChatMessage.AttachmentKind, _ filename: String, waveform: [Float]? = nil
    ) -> ChatMessage.Kind {
        .attachment(Attachment(kind: kind, filename: filename, source: "", waveform: waveform))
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
