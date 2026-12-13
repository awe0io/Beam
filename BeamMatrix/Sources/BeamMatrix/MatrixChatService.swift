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

    private let credentials: MatrixCredentials
    private let paths: StorePaths
    private let roomsBroadcast = Broadcast<[RoomSummary]>()
    private let profileBroadcast = Broadcast<OwnProfile>()
    private var profile = OwnProfile()
    private var avatarURL: String?

    private var client: Client?
    private var syncService: SyncService?
    private var roomListEntries: RoomListEntriesWithDynamicAdaptersResult?
    private var handles: [TaskHandle] = []
    private var roomUpdatesTask: Task<Void, Never>?
    private var starting: Task<Void, Error>?
    private var roomEntries: [Room] = []
    private var myDevicesRoomID: String?

    public init(credentials: MatrixCredentials) {
        self.credentials = credentials
        paths = StorePaths(credentials: credentials)
    }

    // MARK: 同步

    public func start() async throws {
        if let syncService {
            await syncService.start()
            return
        }
        if let starting { return try await starting.value }
        let task = Task { try await self.bootstrap() }
        starting = task
        defer { starting = nil }
        try await task.value
    }

    private func bootstrap() async throws {
        let client = try await buildClient()
        self.client = client

        let syncService = try await client.syncService().finish()
        let roomList = try await syncService.roomListService().allRooms()

        let (updates, continuation) = AsyncStream<[RoomListEntriesUpdate]>.makeStream()
        let entries = roomList.entriesWithDynamicAdapters(pageSize: 500, listener: RoomListListener(continuation: continuation))
        _ = entries.controller().setFilter(kind: .all(filters: [.nonLeft, .nonSpace]))
        roomListEntries = entries
        handles.append(entries.entriesStream())
        roomUpdatesTask = Task { [weak self] in
            for await batch in updates {
                await self?.applyRoomUpdates(batch)
            }
        }

        // 同步出错（断网、服务器重启）过一会儿自己重来。
        handles.append(syncService.state(listener: SyncStateListener { [weak self] state in
            guard state == .error else { return }
            Task {
                try? await Task.sleep(for: .seconds(3))
                await self?.restartSync()
            }
        }))
        self.syncService = syncService
        await syncService.start()

        myDevicesRoomID = await loadMyDevicesRoomID(client)
        await publishRooms()

        if let handle = try? client.subscribeToOwnProfile(listener: ProfileUpdates { [weak self] profile in
            Task { await self?.apply(profile) }
        }) {
            handles.append(handle)
        }
        await refreshProfile()
    }

    private func buildClient() async throws -> Client {
        try paths.create()
        func builder(_ version: SlidingSyncVersionBuilder) -> ClientBuilder {
            ClientBuilder()
                .sessionPaths(dataPath: paths.data.path(percentEncoded: false), cachePath: paths.cache.path(percentEncoded: false))
                .homeserverUrl(url: credentials.homeserver.absoluteString)
                .slidingSyncVersionBuilder(versionBuilder: version)
        }
        // 第一次要联网问服务器支持哪种 Sliding Sync，记下来；之后断网打开也能用本机的库。
        let client: Client
        if let saved = paths.savedSlidingSyncVersion {
            client = try await builder(saved).build()
        } else {
            client = try await builder(.discover).build()
            paths.saveSlidingSyncVersion(client.slidingSyncVersion())
        }
        try await client.restoreSession(session: Session(
            accessToken: credentials.accessToken,
            refreshToken: nil,
            userId: credentials.userID,
            deviceId: credentials.deviceID,
            homeserverUrl: credentials.homeserver.absoluteString,
            oauthData: nil,
            slidingSyncVersion: client.slidingSyncVersion()
        ))
        return client
    }

    private func restartSync() async {
        await syncService?.start()
    }

    public func stop() async {
        await syncService?.stop()
    }

    public func wipe() async {
        await syncService?.stop()
        for handle in handles { handle.cancel() }
        handles = []
        roomUpdatesTask?.cancel()
        roomUpdatesTask = nil
        roomListEntries = nil
        syncService = nil
        client = nil
        roomEntries = []
        roomsBroadcast.send([])
        paths.remove()
    }

    // MARK: 聊天列表

    public nonisolated func rooms() -> AsyncStream<[RoomSummary]> {
        roomsBroadcast.subscribe()
    }

    private func applyRoomUpdates(_ batch: [RoomListEntriesUpdate]) async {
        roomEntries.apply(batch.map { ListDiff<Room>($0) })
        await publishRooms()
    }

    private func publishRooms() async {
        var summaries: [RoomSummary] = []
        for room in roomEntries where room.id() != myDevicesRoomID {
            if let summary = await Self.summary(of: room) { summaries.append(summary) }
        }
        roomsBroadcast.send(summaries)
    }

    private static func summary(of room: Room) async -> RoomSummary? {
        guard let info = try? await room.roomInfo() else { return nil }
        let membership: RoomSummary.Membership
        switch info.membership {
        case .joined: membership = .joined
        case .invited: membership = .invited
        default: return nil
        }
        var preview: String?
        var lastActivity: Date?
        switch await room.latestEvent() {
        case .remote(let timestamp, _, _, _, let content), .local(let timestamp, _, _, let content, _):
            preview = MessageMapping.kind(of: content).map(ChatMessage.preview(of:))
            lastActivity = MessageMapping.date(timestamp)
        case .remoteInvite:
            preview = "邀请你聊天"
        case .none:
            break
        }
        return RoomSummary(
            id: info.id,
            name: info.displayName ?? room.displayName() ?? "未命名的聊天",
            preview: preview,
            lastActivity: lastActivity,
            unreadCount: Int(info.numUnreadMessages),
            isDirect: info.isDirect,
            membership: membership
        )
    }

    // MARK: 会话

    public func open(roomID: String) async throws -> any ChatRoom {
        let client = try readyClient()
        guard let room = try? client.getRoom(roomId: roomID) else { throw ChatServiceError.roomNotFound }
        do {
            return try await MatrixChatRoom.open(room)
        } catch {
            throw ChatServiceError.failed("打不开这个聊天，请稍后再试")
        }
    }

    public func directChat(with user: MatrixUserID) async throws -> String {
        let client = try readyClient()
        let userID = user.description
        if userID == credentials.userID { throw ChatServiceError.cannotChatWithSelf }
        if let room = try? client.getDmRoom(userId: userID) { return room.id() }
        do {
            _ = try await client.getProfile(userId: userID)
        } catch {
            throw ChatServiceError.userNotFound
        }
        do {
            return try await client.createRoom(request: CreateRoomParameters(
                name: nil, isEncrypted: true, isDirect: true,
                visibility: .private, preset: .trustedPrivateChat, invite: [userID]
            ))
        } catch {
            throw ChatServiceError.failed("没能建立聊天，请稍后再试")
        }
    }

    public func myDevicesRoom() async throws -> String {
        let client = try readyClient()
        if let id = myDevicesRoomID { return id }
        if let id = await loadMyDevicesRoomID(client) {
            myDevicesRoomID = id
            await publishRooms()
            return id
        }
        do {
            let id = try await client.createRoom(request: CreateRoomParameters(
                name: "我的设备", isEncrypted: true, isDirect: false,
                visibility: .private, preset: .privateChat
            ))
            let content = try JSONEncoder().encode(["room_id": id])
            try await client.setAccountData(eventType: Self.myDevicesEventType, content: String(decoding: content, as: UTF8.self))
            myDevicesRoomID = id
            await publishRooms()
            return id
        } catch {
            throw ChatServiceError.failed("没能建立“我的设备”，请稍后再试")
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
        return id
    }

    public func acceptInvite(roomID: String) async throws {
        let client = try readyClient()
        guard let room = try? client.getRoom(roomId: roomID) else { throw ChatServiceError.roomNotFound }
        do { try await room.join() } catch { throw ChatServiceError.failed("没能加入，请稍后再试") }
    }

    public func declineInvite(roomID: String) async throws {
        let client = try readyClient()
        guard let room = try? client.getRoom(roomId: roomID) else { throw ChatServiceError.roomNotFound }
        do { try await room.leave() } catch { throw ChatServiceError.failed("没能拒绝，请稍后再试") }
    }

    // MARK: 自己的资料

    public nonisolated func ownProfile() -> AsyncStream<OwnProfile> {
        profileBroadcast.subscribe()
    }

    public func setDisplayName(_ name: String) async throws {
        let client = try readyClient()
        do { try await client.setDisplayName(name: name) } catch { throw ChatServiceError.failed("没改成，请稍后再试") }
        await refreshProfile()
    }

    public func setAvatar(_ data: Data, mimeType: String) async throws {
        let client = try readyClient()
        do { try await client.uploadAvatar(mimeType: mimeType, data: data) } catch { throw ChatServiceError.failed("头像没传上去，请稍后再试") }
        await refreshProfile()
    }

    private func refreshProfile() async {
        guard let client, let profile = try? await client.getProfile(userId: credentials.userID) else { return }
        await apply(profile)
    }

    /// 头像地址变了才重新下载。
    private func apply(_ update: UserProfile) async {
        var next = profile
        next.displayName = update.displayName
        if update.avatarUrl != avatarURL {
            avatarURL = update.avatarUrl
            next.avatar = nil
            if let url = update.avatarUrl, let client, let source = try? MediaSource.fromUrl(url: url) {
                // 服务器不出缩略图就下原图。
                if let thumbnail = try? await client.getMediaThumbnail(mediaSource: source, width: 512, height: 512, animated: false) {
                    next.avatar = thumbnail
                } else {
                    next.avatar = try? await client.getMediaContent(mediaSource: source, progressWatcher: nil)
                }
            }
        }
        guard next != profile else { return }
        profile = next
        profileBroadcast.send(next)
    }

    private func readyClient() throws -> Client {
        guard let client else { throw ChatServiceError.failed("还在连接服务器，请稍等") }
        return client
    }
}

// MARK: - 会话

final class MatrixChatRoom: ChatRoom {
    let id: String
    private let room: Room
    private let timeline: Timeline
    private let state: TimelineState
    private let handle: Mutex<TaskHandle?> = Mutex(nil)

    private init(room: Room, timeline: Timeline) {
        id = room.id()
        self.room = room
        self.timeline = timeline
        state = TimelineState()
    }

    static func open(_ room: Room) async throws -> MatrixChatRoom {
        let chat = MatrixChatRoom(room: room, timeline: try await room.timeline())
        let handle = await chat.timeline.addListener(listener: chat.state)
        chat.handle.withLock { $0 = handle }
        return chat
    }

    func messages() -> AsyncStream<[ChatMessage]> {
        state.broadcast.subscribe()
    }

    func send(text: String) async throws {
        do {
            let content = try messageEventContentNew(msgtype: .text(content: TextMessageContent(body: text, formatted: nil)))
            _ = try await timeline.send(msg: content)
        } catch {
            throw ChatServiceError.failed("没发出去，请稍后再试")
        }
    }

    func loadOlder() async throws -> Bool {
        do {
            return try await timeline.paginateBackwards(numEvents: 40)
        } catch {
            throw ChatServiceError.failed("没能加载更早的消息")
        }
    }

    func markAsRead() async {
        try? await timeline.markAsRead(receiptType: .read)
    }

    func close() {
        handle.withLock { handle in
            handle?.cancel()
            handle = nil
        }
    }

    deinit {
        close()
    }
}

/// 时间线的增量回调：在 SDK 的线程上按顺序来，记下整份条目，换算成消息推出去。
private final class TimelineState: TimelineListener {
    let broadcast = Broadcast<[ChatMessage]>()
    private let items: Mutex<[TimelineItem]> = Mutex([])

    func onUpdate(diff: [TimelineDiff]) {
        let messages = items.withLock { items in
            items.apply(diff.map { ListDiff<TimelineItem>($0) })
            return items.compactMap(MessageMapping.message(from:))
        }
        broadcast.send(messages)
    }
}

// MARK: - SDK 类型换算

enum MessageMapping {
    static func date(_ timestamp: Timestamp) -> Date {
        Date(timeIntervalSince1970: Double(timestamp) / 1000)
    }

    static func message(from item: TimelineItem) -> ChatMessage? {
        guard let event = item.asEvent(), let kind = kind(of: event.content) else { return nil }
        let sendState: ChatMessage.SendState = switch event.localSendState {
        case nil, .some(.sent): .sent
        case .some(.notSentYet): .sending
        case .some(.sendingFailed): .failed
        }
        return ChatMessage(
            id: item.uniqueId().id,
            senderID: event.sender,
            senderName: name(of: event.sender, profile: event.senderProfile),
            isOwn: event.isOwn,
            kind: kind,
            date: date(event.timestamp),
            sendState: sendState
        )
    }

    /// 只认消息类的事件；进群退群、改名这些状态事件现在不显示。
    static func kind(of content: TimelineItemContent) -> ChatMessage.Kind? {
        guard case .msgLike(let like) = content else { return nil }
        switch like.kind {
        case .message(let message):
            switch message.msgType {
            case .text(let text): return .text(text.body)
            case .image(let image): return .attachment(.image, filename: image.filename)
            case .video(let video): return .attachment(.video, filename: video.filename)
            case .audio(let audio): return .attachment(.audio, filename: audio.filename)
            case .file(let file): return .attachment(.file, filename: file.filename)
            default: return .text(message.body)
            }
        case .unableToDecrypt:
            return .undecryptable
        default:
            return nil
        }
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
final class Broadcast<Value: Sendable>: Sendable {
    private struct State {
        var latest: Value?
        var subscribers: [UUID: AsyncStream<Value>.Continuation] = [:]
    }

    private let state = Mutex(State())

    func subscribe() -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream<Value>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        let latest = state.withLock { state in
            state.subscribers[id] = continuation
            return state.latest
        }
        if let latest { continuation.yield(latest) }
        continuation.onTermination = { [weak self] _ in
            _ = self?.state.withLock { $0.subscribers.removeValue(forKey: id) }
        }
        return stream
    }

    func send(_ value: Value) {
        let subscribers = state.withLock { state in
            state.latest = value
            return Array(state.subscribers.values)
        }
        for continuation in subscribers { continuation.yield(value) }
    }
}

// MARK: - 本机存储

/// 这个账号 + 设备在本机的 SDK 数据库目录：数据放 Application Support（不进 iCloud 备份），
/// 缓存放 Caches。再记一下服务器用哪种 Sliding Sync。
struct StorePaths: Sendable {
    let data: URL
    let cache: URL
    private let versionKey: String

    init(credentials: MatrixCredentials) {
        let folder = Self.folderName(userID: credentials.userID, deviceID: credentials.deviceID)
        let fileManager = FileManager.default
        data = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Matrix", directoryHint: .isDirectory)
            .appending(path: folder, directoryHint: .isDirectory)
        cache = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "Matrix", directoryHint: .isDirectory)
            .appending(path: folder, directoryHint: .isDirectory)
        versionKey = "slidingSyncVersion.\(folder)"
    }

    /// 文件名里只留字母数字，`@lin:beam.awe0.com` + `ABCDEF` → `lin_beam_awe0_com-ABCDEF`。
    static func folderName(userID: String, deviceID: String) -> String {
        func clean(_ text: String) -> String {
            String(text.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" })
                .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        }
        return "\(clean(userID))-\(clean(deviceID))"
    }

    func create() throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: data, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: cache, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var dataURL = data
        try? dataURL.setResourceValues(values)
    }

    func remove() {
        try? FileManager.default.removeItem(at: data)
        try? FileManager.default.removeItem(at: cache)
        UserDefaults.standard.removeObject(forKey: versionKey)
    }

    var savedSlidingSyncVersion: SlidingSyncVersionBuilder? {
        switch UserDefaults.standard.string(forKey: versionKey) {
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
        if let name { UserDefaults.standard.set(name, forKey: versionKey) }
    }
}
