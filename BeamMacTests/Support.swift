import BeamCore
import Foundation
import Synchronization
import Testing
@testable import Beam

/// App 的单元测试都放在这一个套件下、一个接一个跑：它们共用暂存目录、推送记号和网络桩。
@Suite(.serialized) @MainActor enum AppTests {}

/// 等到条件成立，最多 10 秒。
@MainActor func eventually(_ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition() {
        guard ContinuousClock.now < deadline else { return false }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}

/// 给“不该发生的事”留一点发生的时间。
func settle() async {
    try? await Task.sleep(for: .milliseconds(300))
}

/// 不打开就一直等着的闸：装成慢网络。和 Matrix SDK 一样不理会任务取消。
final class TestGate: Sendable {
    private let state = Mutex<(isOpen: Bool, waiting: [CheckedContinuation<Void, Never>])>((false, []))

    init(isOpen: Bool = false) {
        if isOpen { open() }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let isOpen = state.withLock { state in
                if !state.isOpen { state.waiting.append(continuation) }
                return state.isOpen
            }
            if isOpen { continuation.resume() }
        }
    }

    func open() {
        let waiting = state.withLock { state in
            defer { state = (true, []) }
            return state.waiting
        }
        waiting.forEach { $0.resume() }
    }
}

// MARK: - 网络桩

/// 账号接口的桩：按“方法 路径”和请求体回状态码和 JSON。
final class StubServer: URLProtocol {
    /// 返回 (状态码, JSON)。
    typealias Handler = @Sendable (_ route: String, _ body: String) -> (Int, String)
    private static let handler = Mutex<Handler?>(nil)

    static func client(_ handler: @escaping Handler) -> MatrixAccountClient {
        self.handler.withLock { $0 = handler }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubServer.self]
        return MatrixAccountClient(session: URLSession(configuration: configuration))
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let body = request.httpBody ?? request.httpBodyStream.map(Self.read) ?? Data()
        let route = "\(request.httpMethod ?? "GET") \(url.path())"
        let handler = Self.handler.withLock { $0 }
        let (status, json) = handler?(route, String(decoding: body, as: UTF8.self)) ?? (404, #"{"errcode":"M_NOT_FOUND"}"#)
        guard let response = HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { return data }
            data.append(buffer, count: count)
        }
    }
}

// MARK: - 聊天桩

/// 一个打开的会话：发送、下载、问上传上限都能卡在半路。
final class FakeRoom: ChatRoom {
    struct State {
        var limitAsked = 0
        /// 走到 `send(file:)` 的文件名，按先后。
        var sending: [String] = []
        /// 真的发出去的（卡住放行以后，任务没被取消）。
        var sent: [String] = []
        /// 发出去的每一项在回复哪条（和 `sent` 对应）。
        var repliedTo: [String?] = []
        /// 开始下的附件来源。
        var downloadsStarted: [String] = []
        /// 下完了的附件来源，和那时任务是不是已经取消了。
        var downloadsFinished: [String: Bool] = [:]
        /// 往前翻了几次。
        var olderLoads = 0
        /// 标了几次已读。
        var reads = 0
    }

    let id = "!room:beam.example.com"
    let limitGate: TestGate
    let sendGate: TestGate
    let downloadGate: TestGate
    /// 这些来源马上下载失败，不等闸。
    let failingSources: Set<String>
    /// 往前翻的结果：到头了没有；nil 是翻失败。
    let olderResult: Bool?
    /// 前几次 `send(file:)` 没交给 SDK 就报错。
    private let failingSends: Mutex<Int>
    private let state = Mutex(State())
    private let stream = AsyncStream.makeStream(of: [ChatMessage].self)

    init(limitGate: TestGate = TestGate(isOpen: true), sendGate: TestGate = TestGate(isOpen: true),
         downloadGate: TestGate = TestGate(isOpen: true), failingSources: Set<String> = [], olderResult: Bool? = true,
         failingSends: Int = 0) {
        self.failingSends = Mutex(failingSends)
        self.limitGate = limitGate
        self.sendGate = sendGate
        self.downloadGate = downloadGate
        self.failingSources = failingSources
        self.olderResult = olderResult
    }

    var log: State { state.withLock { $0 } }

    /// 退到后台放开了 SDK：消息流结束，会话页会重新打开会话。
    func endMessages() { stream.continuation.finish() }

    /// 同步来一份消息。
    func push(_ messages: [ChatMessage]) { stream.continuation.yield(messages) }

    func messages() -> AsyncStream<[ChatMessage]> { stream.stream }
    func membershipWarning() -> AsyncStream<String?> { AsyncStream { $0.finish() } }
    func identityChanges() -> AsyncStream<[IdentityChange]> { AsyncStream { $0.finish() } }

    func uploadLimit() async -> Int64? {
        state.withLock { $0.limitAsked += 1 }
        await limitGate.wait()
        return nil
    }

    func send(file: OutgoingFile, replyingTo messageID: String?) async throws {
        state.withLock { $0.sending.append(file.filename) }
        await sendGate.wait()
        let fails = failingSends.withLock { left in
            defer { left = max(0, left - 1) }
            return left > 0
        }
        if fails { throw ChatServiceError.failed("还没核对清楚") }
        // 和 MatrixChatRoom 一样：交给 SDK 之前看一眼取消没有。
        try Task.checkCancellation()
        state.withLock {
            $0.sent.append(file.filename)
            $0.repliedTo.append(messageID)
        }
    }

    func download(_ attachment: BeamCore.Attachment, progress: (@Sendable (Double) -> Void)?) async throws -> URL {
        state.withLock { $0.downloadsStarted.append(attachment.source) }
        if failingSources.contains(attachment.source) { throw ChatServiceError.failed("下载失败：\(attachment.source)") }
        await downloadGate.wait()
        let cancelled = Task.isCancelled
        state.withLock { $0.downloadsFinished[attachment.source] = cancelled }
        return URL(filePath: "/tmp/beam-tests/\(attachment.filename)")
    }

    func acceptIdentityChanges(_ changes: [IdentityChange]) async throws {}
    func send(text: String) async throws {}
    func send(text: FormattedText, replyingTo messageID: String?) async throws {}
    func edit(messageID: String, text: FormattedText) async throws {}
    func retryEdit(messageID: String, text: FormattedText?) async throws {}
    func send(location: SharedLocation, accuracy: Double?, replyingTo messageID: String?) async throws {}
    func send(poll: PollDraft) async throws {}
    func vote(messageID: String, optionIDs: [String]) async throws {}
    func endPoll(messageID: String) async throws {}
    func toggleReaction(_ key: String, messageID: String) async throws {}
    func redact(messageID: String) async throws {}
    func report(messageID: String, reason: String) async throws {}
    func retrySend(messageID: String) async throws {}
    func discardUnsent(messageID: String) async throws {}
    func imageData(for attachment: BeamCore.Attachment) async throws -> Data { throw ChatServiceError.unavailable }
    func loadOlder() async throws -> Bool {
        state.withLock { $0.olderLoads += 1 }
        guard let olderResult else { throw ChatServiceError.failed("没能加载更早的消息") }
        return olderResult
    }
    func markAsRead(publicly: Bool) async -> Bool {
        state.withLock { $0.reads += 1 }
        return true
    }
    func close() {}
}

/// 聊天服务：记下开停、关闭、删库的先后，能报认证错误；其余的都是空的。
final class FakeChatService: ChatService {
    enum Event: Equatable { case start, stop, close, wipe }

    private struct State {
        var events: [Event] = []
        var roomSubscriptions = 0
        var rooms: [FakeRoom] = []
        var opened = 0
        var lastIdentityResetEnableRecovery: Bool?
        /// 走到服务器的置顶改动，按先后。
        var pins: [Bool] = []
    }

    private let state = Mutex(State())
    private let auth = AsyncStream.makeStream(of: Bool.self)
    private let roomList = AsyncStream.makeStream(of: [RoomSummary].self)
    /// 置顶走到服务器时等它；`failsPinning` 时放行后报错。
    let pinGate: TestGate
    let failsPinning: Bool
    private let onEvent: (@Sendable (Event) -> Void)?
    /// 第二次开始打开会话时等它（装成退到后台后还没重新连上）。
    let reopenGate: TestGate

    init(rooms: [FakeRoom] = [], reopenGate: TestGate = TestGate(isOpen: true),
         pinGate: TestGate = TestGate(isOpen: true), failsPinning: Bool = false, onEvent: (@Sendable (Event) -> Void)? = nil) {
        self.pinGate = pinGate
        self.failsPinning = failsPinning
        self.reopenGate = reopenGate
        self.onEvent = onEvent
        state.withLock { $0.rooms = rooms }
    }

    var events: [Event] { state.withLock { $0.events } }
    var roomSubscriptions: Int { state.withLock { $0.roomSubscriptions } }
    var opened: Int { state.withLock { $0.opened } }
    var lastIdentityResetEnableRecovery: Bool? { state.withLock { $0.lastIdentityResetEnableRecovery } }
    var pins: [Bool] { state.withLock { $0.pins } }

    func failAuth(soft: Bool = false) { auth.continuation.yield(soft) }

    private func record(_ event: Event) {
        state.withLock { $0.events.append(event) }
        onEvent?(event)
    }

    func start() async throws { record(.start) }
    func stop() async { record(.stop) }
    func close() async { record(.close) }
    func wipe() async { record(.wipe) }
    func authErrors() -> AsyncStream<Bool> { auth.stream }

    func rooms() -> AsyncStream<[RoomSummary]> {
        state.withLock { $0.roomSubscriptions += 1 }
        return roomList.stream
    }

    /// 服务推来一份聊天列表。
    func pushRooms(_ rooms: [RoomSummary]) { roomList.continuation.yield(rooms) }

    func open(roomID: String) async throws -> any ChatRoom {
        let (index, room) = state.withLock { state -> (Int, FakeRoom?) in
            defer { state.opened += 1 }
            return (state.opened, state.rooms.indices.contains(state.opened) ? state.rooms[state.opened] : nil)
        }
        if index > 0 { await reopenGate.wait() }
        guard let room else { throw ChatServiceError.roomNotFound }
        return room
    }

    func reconnect() async {}
    func suspend() async {}
    func registerPush(_ registration: PushRegistration) async throws {}
    func unregisterPush(pushkey: String, appID: String) async throws {}
    func syncStatus() -> AsyncStream<SyncStatus> { AsyncStream { $0.finish() } }
    func loadMoreRooms() async {}
    func openServerConsole(roomID: String) async throws -> any ChatRoom { throw ChatServiceError.unavailable }
    func serverConsoleRoomID() async -> String? { nil }
    func openMedia(roomID: String) async throws -> any ChatRoom { throw ChatServiceError.unavailable }
    func directChat(with user: MatrixUserID) async throws -> String { throw ChatServiceError.unavailable }
    func myDevicesRoom() async throws -> String { throw ChatServiceError.unavailable }
    func displayName(of user: MatrixUserID) async throws -> String { throw ChatServiceError.unavailable }
    func createGroup(name: String?, members: [MatrixUserID]) async throws -> String { throw ChatServiceError.unavailable }
    /// 邀请不成的人；都邀请过谁（一次一组）。
    let uninvitable = Mutex<Set<MatrixUserID>>([])
    let invitations = Mutex<[[MatrixUserID]]>([])
    func invite(_ users: [MatrixUserID], to roomID: String) async throws -> [MatrixUserID] {
        invitations.withLock { $0.append(users) }
        return uninvitable.withLock { failing in users.filter(failing.contains) }
    }
    func acceptInvite(roomID: String) async throws {}
    func declineInvite(roomID: String) async throws {}
    func ownProfile() -> AsyncStream<OwnProfile> { AsyncStream { $0.finish() } }
    func setDisplayName(_ name: String) async throws {}
    func setAvatar(_ data: Data, mimeType: String) async throws {}
    func avatarThumbnail(_ url: String) async -> Data? { nil }
    func attachmentCacheSize() async -> Int64 { 0 }
    func clearAttachmentCache() async {}
    func roomDetails(roomID: String) async throws -> RoomDetails { throw ChatServiceError.unavailable }
    func renameRoom(roomID: String, to name: String) async throws {}
    func leave(roomID: String) async throws {}
    func setPinned(roomID: String, _ pinned: Bool) async throws {
        state.withLock { $0.pins.append(pinned) }
        await pinGate.wait()
        if failsPinning { throw ChatServiceError.failed("没能置顶") }
    }
    func setMuted(roomID: String, _ muted: Bool) async throws {}
    func setRead(roomID: String, _ read: Bool, publicly: Bool) async throws {}
    func block(userID: String) async throws {}
    func unblock(userID: String) async throws {}
    func blockedUsers() async throws -> [String] { [] }
    func report(userID: String, reason: String) async throws {}
    func report(roomID: String, reason: String) async throws {}
    func recoveryStatus() -> AsyncStream<RecoveryStatus> { AsyncStream { $0.finish() } }
    func enableRecovery() async throws -> String { throw ChatServiceError.unavailable }
    func resetRecoveryKey() async throws -> String { throw ChatServiceError.unavailable }
    func recover(with key: String) async throws {}
    func startIdentityReset() async throws -> IdentityResetAuth { .none }
    func finishIdentityReset(password: String?, enableRecovery: Bool) async throws -> String? {
        state.withLock { $0.lastIdentityResetEnableRecovery = enableRecovery }
        return enableRecovery ? "AAAA BBBB CCCC" : nil
    }
    func cancelIdentityReset() async {}
    func signOutRisk() async -> SignOutRisk { .none }
    func finishBackupUpload(timeout: Duration) async -> Bool { true }
    func grantQRLogin(_ qrCode: Data) async throws -> any QRGrant { throw ChatServiceError.unavailable }
    func deviceVerification() -> AsyncStream<DeviceVerification> { AsyncStream { $0.finish() } }
    func verificationEvents() -> AsyncStream<VerificationEvent> { AsyncStream { $0.finish() } }
    func canVerifyWithOtherDevice() async -> Bool? { nil }
    func requestVerification() async throws {}
    func requestUserVerification(userID: String) async throws {}
    func acceptVerification(_ request: VerificationRequest) async throws {}
    func declineVerification(_ request: VerificationRequest) async {}
    func confirmVerification(matches: Bool) async throws {}
    func cancelVerification() async {}
    func deviceRemovalURL(_ deviceID: String) async -> URL? { nil }
    func accountDeactivationURL() async -> URL? { nil }
}
