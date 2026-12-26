import Foundation

/// 一对一通话的信令（docs/CALLS.md）：只走 Matrix 加密的 to-device 消息，不写进聊天。
public struct CallSignal: Sendable, Equatable {
    /// to-device 的事件类型。
    public static let eventType = "io.awe0.beam.call"

    public enum Body: Sendable, Equatable {
        /// 主叫发给对方所有设备，响铃期间隔几秒重发一次：对方的通知扩展解密消息时可能把第一次的收走。
        case invite(roomID: String, isVideo: Bool, expiresAt: Date)
        /// 被叫的一台设备接了。
        case accept
        /// 主叫发给没接的设备：`deviceID` 那台接了。
        case answeredElsewhere(deviceID: String)
        case offer(sdp: String)
        case answer(sdp: String)
        case candidates([IceCandidate])
        /// 自己的摄像头开着没有。
        case camera(isOn: Bool)
        /// 连接断了，请主叫重新协商。
        case restart
        case hangup(HangupReason)
    }

    public enum HangupReason: String, Sendable, Codable {
        /// 接通以后挂断。
        case ended
        /// 主叫没等到接就取消，或者响铃到时间了。
        case cancelled
        case declined
        case busy
        /// 接了但没连上，或者断线了。
        case failed
    }

    public struct IceCandidate: Sendable, Equatable, Codable {
        public var sdp: String
        public var mid: String?
        public var line: Int32

        public init(sdp: String, mid: String?, line: Int32) {
            self.sdp = sdp
            self.mid = mid
            self.line = line
        }
    }

    public var callID: String
    public var body: Body

    public init(callID: String, body: Body) {
        self.callID = callID
        self.body = body
    }
}

extension CallSignal {
    private struct Wire: Codable {
        var version = 1
        var call_id: String
        var kind: String
        var room_id: String?
        var video: Bool?
        var expires_at: Int64?
        var device_id: String?
        var sdp: String?
        var candidates: [IceCandidate]?
        var reason: String?
    }

    /// SDP 一般几 KB，留足余量；再大就是有人捣乱。
    private static let maxLength = 200_000
    private static let maxCandidates = 100

    public func json() throws -> String {
        var wire = Wire(call_id: callID, kind: "")
        switch body {
        case .invite(let roomID, let isVideo, let expiresAt):
            wire.kind = "invite"
            wire.room_id = roomID
            wire.video = isVideo
            wire.expires_at = Int64((expiresAt.timeIntervalSince1970 * 1000).rounded())
        case .accept: wire.kind = "accept"
        case .answeredElsewhere(let deviceID):
            wire.kind = "answered_elsewhere"
            wire.device_id = deviceID
        case .offer(let sdp):
            wire.kind = "offer"
            wire.sdp = sdp
        case .answer(let sdp):
            wire.kind = "answer"
            wire.sdp = sdp
        case .candidates(let candidates):
            wire.kind = "candidates"
            wire.candidates = candidates
        case .camera(let isOn):
            wire.kind = "camera"
            wire.video = isOn
        case .restart: wire.kind = "restart"
        case .hangup(let reason):
            wire.kind = "hangup"
            wire.reason = reason.rawValue
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(wire), as: UTF8.self)
    }

    /// 认不出、缺东西的都是 nil（以后的版本多出来的种类也是）。
    public init?(json: String) {
        guard json.utf8.count <= Self.maxLength,
              let wire = try? JSONDecoder().decode(Wire.self, from: Data(json.utf8)),
              !wire.call_id.isEmpty, wire.call_id.count <= 128 else { return nil }
        callID = wire.call_id
        switch wire.kind {
        case "invite":
            guard let roomID = wire.room_id, let expiresAt = wire.expires_at else { return nil }
            body = .invite(roomID: roomID, isVideo: wire.video ?? false,
                           expiresAt: Date(timeIntervalSince1970: Double(expiresAt) / 1000))
        case "accept": body = .accept
        case "answered_elsewhere":
            guard let deviceID = wire.device_id else { return nil }
            body = .answeredElsewhere(deviceID: deviceID)
        case "offer":
            guard let sdp = wire.sdp else { return nil }
            body = .offer(sdp: sdp)
        case "answer":
            guard let sdp = wire.sdp else { return nil }
            body = .answer(sdp: sdp)
        case "candidates":
            guard let candidates = wire.candidates, candidates.count <= Self.maxCandidates else { return nil }
            body = .candidates(candidates)
        case "camera": body = .camera(isOn: wire.video ?? false)
        case "restart": body = .restart
        case "hangup": body = .hangup(wire.reason.flatMap(HangupReason.init) ?? .ended)
        default: return nil
        }
    }
}

/// 对方的一台设备。只能用加密层核实过的发送者来填，不用消息里自己写的。
public struct CallPeer: Sendable, Equatable, Hashable {
    public var userID: String
    public var deviceID: String

    public init(userID: String, deviceID: String) {
        self.userID = userID
        self.deviceID = deviceID
    }
}

public struct ReceivedCallSignal: Sendable, Equatable {
    public var signal: CallSignal
    public var from: CallPeer

    public init(signal: CallSignal, from: CallPeer) {
        self.signal = signal
        self.from = from
    }
}

/// 转发服务器的临时账号（`/_matrix/client/v3/voip/turnServer`）。
public struct CallRelay: Sendable, Equatable, Decodable {
    public var uris: [String]
    public var username: String?
    public var password: String?

    public init(uris: [String], username: String? = nil, password: String? = nil) {
        self.uris = uris
        self.username = username
        self.password = password
    }
}

/// 通话要的收发，`MatrixChatService` 实现。单独一个协议，不塞进 `ChatService`。
public protocol CallTransport: AnyObject, Sendable {
    func callSignals() -> AsyncStream<ReceivedCallSignal>
    /// `deviceID` 是 nil 就发给这个人的所有设备。一台都没送到就抛错。
    func send(_ signal: CallSignal, to userID: String, deviceID: String?) async throws
    /// 能不能和这个人在这个聊天里通话：两个人都在的加密私聊、没拉黑、加密身份没有没确认的变化。
    func canCall(_ userID: String, in roomID: String) async -> Bool
    /// 这个人在聊天里的姓名；没设过、问不到是 nil。
    func memberName(_ userID: String, in roomID: String) async -> String?
    /// 服务器没配转发就是 nil；问不到抛错。
    func relayServers() async throws -> CallRelay?
    /// 叫醒对方没开着的 App（`CallRing`）。
    func wake(callID: String, isVideo: Bool, in roomID: String) async throws
    /// 往聊天里写一条通话记录。
    func post(_ record: CallRecord, callID: String, in roomID: String) async throws
}
