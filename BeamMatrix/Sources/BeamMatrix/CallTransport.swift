import BeamCore
import Foundation
import MatrixRustSDK

/// 通话的收发（docs/CALLS.md）：信令走加密的 to-device 消息，来电和记录写进聊天。
extension MatrixChatService: CallTransport {
    public nonisolated func callSignals() -> AsyncStream<ReceivedCallSignal> {
        callRelay.subscribe()
    }

    public func send(_ signal: CallSignal, to userID: String, deviceID: String?) async throws {
        let client = try await readyClient()
        // 送不到的设备（没有一次性密钥、早就不用了的）不算失败，对方别的设备收得到就行。
        _ = try await client.sendEncryptedToDeviceMessage(
            eventType: CallSignal.eventType, recipients: [userID: [deviceID ?? "*"]], content: try signal.json())
    }

    public func canCall(_ userID: String, in roomID: String) async -> Bool {
        guard userID != credentials.userID, let client = try? await readyClient(),
              let room = try? client.getRoom(roomId: roomID), room.membership() == .joined,
              await room.isEncrypted(), await room.isDirect(),
              // 拉黑名单读不到就当拉黑了：宁可不响。
              let blocked = try? await client.ignoredUsers(), !blocked.contains(userID),
              let peer = try? await room.member(userId: userID), peer.membership == .join,
              await Self.onlyMembers([credentials.userID, userID], in: room)
        else { return false }
        // 和发消息同一道关：私聊的人数核对过、对方没有没确认的身份变化。
        if let limit = await memberLimit(of: room) { gate.watch(room, limit: limit, me: credentials.userID, client: client) }
        gate.watchIdentity(room)
        let deadline = ContinuousClock.now + .seconds(8)
        while !gate.isAllowed(roomID) {
            guard gate.warning(for: roomID) == nil || gate.isChecking(roomID), ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(200))
            if Task.isCancelled { return false }
        }
        return true
    }

    public func memberName(_ userID: String, in roomID: String) async -> String? {
        guard let client = try? await readyClient(), let room = try? client.getRoom(roomId: roomID),
              let name = try? await room.member(userId: userID).displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return nil }
        return name
    }

    public func relayServers() async throws -> CallRelay? {
        let unreachable = ChatServiceError.failed(localized("暂时连不上服务器，请稍后再试"))
        let client = try await readyClient()
        guard let session = try? client.session(), let base = URL(string: session.homeserverUrl) else { throw unreachable }
        var request = URLRequest(url: base.appending(path: "_matrix/client/v3/voip/turnServer"))
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 10
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode
        else { throw unreachable }
        // 没配转发的服务器回 404 或者空的。
        if status == 404 { return nil }
        guard status == 200 else { throw unreachable }
        guard let relay = try? JSONDecoder().decode(CallRelay.self, from: data), !relay.uris.isEmpty else { return nil }
        return relay
    }

    public func wake(callID: String, isVideo: Bool, in roomID: String) async throws {
        try await sendToRoom(CallRing.eventType(isVideo: isVideo), try CallRing.content(callID: callID), roomID: roomID)
    }

    public func post(_ record: CallRecord, callID: String, in roomID: String) async throws {
        try await sendToRoom("m.room.message", try record.content(callID: callID), roomID: roomID)
    }

    /// 直接发，不进队列：来电晚到了没有意义，记录发不出去也不该堵住后面的消息。
    private func sendToRoom(_ type: String, _ content: String, roomID: String) async throws {
        let client = try await readyClient()
        guard let room = try client.getRoom(roomId: roomID) else { throw ChatServiceError.roomNotFound }
        guard gate.isAllowed(roomID) else { throw ChatServiceError.unavailable }
        _ = try await room.sendRaw(eventType: type, content: content,
                                   requestConfigOverride: RequestConfigOverride(retryLimit: 3, timeout: 15_000))
    }
}

/// SDK 收到的通话信令。只认加密层核实过的发送者：明文来的、说不出是哪台设备发的都丢掉。
final class CallSignalListener: ToDeviceMessageListener {
    private let relay: EventRelay<ReceivedCallSignal>

    init(relay: EventRelay<ReceivedCallSignal>) {
        self.relay = relay
    }

    func onMessage(message: ToDeviceMessage) {
        guard let received = Self.received(message) else { return }
        relay.send(received)
    }

    static func received(_ message: ToDeviceMessage) -> ReceivedCallSignal? {
        guard message.eventType == CallSignal.eventType, let info = message.encryptionInfo, let device = info.senderDeviceId,
              let signal = CallSignal(json: message.content) else { return nil }
        return ReceivedCallSignal(signal: signal, from: CallPeer(userID: info.senderId, deviceID: device))
    }
}
