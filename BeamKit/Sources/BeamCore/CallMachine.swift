import Foundation

/// 正在进行的一次通话。
public struct Call: Sendable, Equatable, Identifiable {
    public enum Phase: Sendable, Equatable {
        case ringing
        /// 接了，两台设备正在连。
        case connecting
        case connected(since: Date)
    }

    public var id: String
    public var roomID: String
    public var peerUserID: String
    /// 主叫：接了的那台；被叫：打来的那台。
    public var peerDeviceID: String?
    public var isOutgoing: Bool
    public var isVideo: Bool
    public var phase: Phase = .ringing
    /// 响铃到什么时候。
    public var expiresAt: Date

    public var connectedAt: Date? {
        if case .connected(let since) = phase { return since }
        return nil
    }
}

/// 通话的状态机（docs/CALLS.md“一次通话”）：收到什么、该做什么都在这里决定，不碰网络、麦克风和界面。
/// 同一时间只有一个通话。
public struct CallMachine: Sendable {
    /// 响铃多久没人接就算了（通知铃声最长也是 30 秒）。
    public static let ringTime: TimeInterval = 30
    /// 响铃期间隔多久重发一次邀请。
    public static let inviteInterval: TimeInterval = 4
    /// 接了以后多久还没连上就算没接通。
    public static let connectTime: TimeInterval = 25
    /// 两台手机的钟可能差一点。
    static let clockGrace: TimeInterval = 5

    public enum Action: Sendable, Equatable {
        /// `deviceID` 是 nil 就发给这个人的所有设备。
        case send(CallSignal, userID: String, deviceID: String?)
        /// 响铃：叫系统来电界面。
        case ring(Call)
        /// 叫醒对方没开着的 App（`CallRing`）。
        case wake(Call)
        /// 往聊天里写一条记录（主叫才写）。
        case post(CallRecord, Call)
        /// 开始连媒体。`isOffering`：由这边先开口（主叫）。
        case startMedia(Call, isOffering: Bool)
        /// 交给媒体层：对方的 SDP、网络地址、摄像头开关、重连请求。
        case media(CallSignal.Body)
        case ended(Call, CallRecord.Outcome)
    }

    public private(set) var call: Call?
    private let userID: String
    private let deviceID: String
    private var lastInviteAt: Date?
    private var acceptedAt: Date?
    /// 处理过的通话编号：重发的、晚到的邀请不再响一次。
    private var finished: [String] = []
    /// 邀请还在核对（`CallTransport.canCall`），对方先取消了：核对完也不响。
    private var cancelled: [Cancelled] = []

    private struct Cancelled: Equatable {
        let callID: String
        let userID: String
    }

    public init(userID: String, deviceID: String) {
        self.userID = userID
        self.deviceID = deviceID
    }

    // MARK: 这边的操作

    public mutating func place(id: String = UUID().uuidString, roomID: String, to peer: String, isVideo: Bool, now: Date) -> [Action] {
        guard call == nil else { return [] }
        let call = Call(id: id, roomID: roomID, peerUserID: peer, isOutgoing: true, isVideo: isVideo,
                        expiresAt: now.addingTimeInterval(Self.ringTime))
        self.call = call
        lastInviteAt = now
        return [invite(call), .wake(call)]
    }

    public mutating func accept(now: Date) -> [Action] {
        guard var call, !call.isOutgoing, call.phase == .ringing else { return [] }
        call.phase = .connecting
        self.call = call
        acceptedAt = now
        return [send(.accept), .startMedia(call, isOffering: false)]
    }

    /// 挂断、取消、拒接，看现在到哪一步。
    public mutating func hangUp(now: Date) -> [Action] {
        guard let call else { return [] }
        if case .ringing = call.phase {
            return call.isOutgoing
                ? end(.cancelled, telling: .cancelled, now: now) : end(.declined, telling: .declined, now: now)
        }
        return end(call.connectedAt == nil ? .cancelled : .answered, telling: .ended, now: now)
    }

    public mutating func mediaConnected(now: Date) {
        guard var call, call.phase == .connecting else { return }
        call.phase = .connected(since: now)
        self.call = call
    }

    /// 连不上、断线太久、麦克风打不开。
    public mutating func mediaFailed(now: Date) -> [Action] {
        guard let call else { return [] }
        return end(call.connectedAt == nil ? .failed : .answered, telling: .failed, now: now)
    }

    /// 每秒叫一次：重发邀请，看有没有到时间。
    public mutating func tick(now: Date) -> [Action] {
        guard let call else { return [] }
        switch call.phase {
        case .connected: return []
        case .connecting:
            guard let acceptedAt, now.timeIntervalSince(acceptedAt) >= Self.connectTime else { return [] }
            return mediaFailed(now: now)
        case .ringing where call.isOutgoing:
            if now >= call.expiresAt { return end(.missed, telling: .cancelled, now: now) }
            guard let lastInviteAt, now.timeIntervalSince(lastInviteAt) >= Self.inviteInterval else { return [] }
            self.lastInviteAt = now
            return [invite(call)]
        case .ringing:
            // 主叫到时间会说一声；它断网了、没说到，这边自己停。
            return now >= call.expiresAt.addingTimeInterval(Self.clockGrace) ? end(.missed, telling: nil, now: now) : []
        }
    }

    // MARK: 收到的

    /// 邀请之外的都直接交进来；邀请要先核对过人和聊天（`CallTransport.canCall`）。
    public mutating func receive(_ signal: CallSignal, from peer: CallPeer, now: Date) -> [Action] {
        if case .invite(let roomID, let isVideo, let expiresAt) = signal.body {
            return receiveInvite(id: signal.callID, roomID: roomID, isVideo: isVideo, expiresAt: expiresAt, from: peer, now: now)
        }
        guard let call, call.id == signal.callID, call.peerUserID == peer.userID else {
            switch signal.body {
            case .hangup, .answeredElsewhere:
                cancelled.append(Cancelled(callID: signal.callID, userID: peer.userID))
                if cancelled.count > 50 { cancelled.removeFirst() }
            default: break
            }
            return []
        }
        if call.isOutgoing, call.phase == .ringing {
            return receiveWhileCalling(signal.body, call: call, from: peer, now: now)
        }
        guard peer.deviceID == call.peerDeviceID else {
            // 另一台也点了接，慢了一步。
            if call.isOutgoing, signal.body == .accept, let chosen = call.peerDeviceID {
                return [.send(CallSignal(callID: call.id, body: .answeredElsewhere(deviceID: chosen)),
                              userID: peer.userID, deviceID: peer.deviceID)]
            }
            return []
        }
        switch signal.body {
        case .invite, .accept: return []
        case .answeredElsewhere(let chosen):
            guard !call.isOutgoing, chosen != deviceID else { return [] }
            return end(.answered, telling: nil, now: now)
        case .offer, .answer, .candidates, .camera, .restart:
            guard call.phase != .ringing else { return [] }
            return [.media(signal.body)]
        case .hangup(let reason):
            if call.phase == .ringing { return end(.missed, telling: nil, now: now) }
            if call.connectedAt != nil { return end(.answered, telling: nil, now: now) }
            return end(reason == .failed ? .failed : .cancelled, telling: nil, now: now)
        }
    }

    /// 要不要去核对这个邀请：过期了、处理过、正在响的那个重发的，都不用。
    public func wants(_ signal: CallSignal, now: Date) -> Bool {
        guard case .invite(_, _, let expiresAt) = signal.body else { return true }
        return expiresAt.addingTimeInterval(Self.clockGrace) > now
            && expiresAt.timeIntervalSince(now) <= Self.ringTime + 60
            && signal.callID != call?.id && !finished.contains(signal.callID)
    }

    private mutating func receiveInvite(
        id: String, roomID: String, isVideo: Bool, expiresAt: Date, from peer: CallPeer, now: Date
    ) -> [Action] {
        let signal = CallSignal(callID: id, body: .invite(roomID: roomID, isVideo: isVideo, expiresAt: expiresAt))
        guard wants(signal, now: now), peer.userID != userID,
              !cancelled.contains(Cancelled(callID: id, userID: peer.userID)) else { return [] }
        var incoming = Call(id: id, roomID: roomID, peerUserID: peer.userID, peerDeviceID: peer.deviceID,
                            isOutgoing: false, isVideo: isVideo, expiresAt: expiresAt)
        guard let current = call else {
            call = incoming
            return [.ring(incoming)]
        }
        guard current.isOutgoing, current.phase == .ringing, current.peerUserID == peer.userID, current.roomID == roomID else {
            return [.send(CallSignal(callID: id, body: .hangup(.busy)), userID: peer.userID, deviceID: peer.deviceID)]
        }
        // 两边同时互打：用户 ID 小的那边打的留下。对方按同一条规矩，会来接我们的这个。
        guard peer.userID < userID else { return [] }
        finish(current.id)
        incoming.phase = .connecting
        incoming.isVideo = isVideo || current.isVideo
        call = incoming
        acceptedAt = now
        // 自己打的那个悄悄作废：告诉对方的设备别再响，不写记录。
        return [
            .send(CallSignal(callID: current.id, body: .hangup(.cancelled)), userID: peer.userID, deviceID: nil),
            send(.accept), .startMedia(incoming, isOffering: false),
        ]
    }

    private mutating func receiveWhileCalling(_ body: CallSignal.Body, call: Call, from peer: CallPeer, now: Date) -> [Action] {
        switch body {
        case .accept:
            var call = call
            call.phase = .connecting
            call.peerDeviceID = peer.deviceID
            self.call = call
            acceptedAt = now
            return [
                .send(CallSignal(callID: call.id, body: .answeredElsewhere(deviceID: peer.deviceID)), userID: peer.userID, deviceID: nil),
                .startMedia(call, isOffering: true),
            ]
        case .hangup(.busy): return end(.busy, telling: .cancelled, now: now)
        // 一台拒接就算拒接，别的设备跟着停。
        case .hangup: return end(.declined, telling: .cancelled, now: now)
        default: return []
        }
    }

    // MARK: 收尾

    private mutating func end(_ outcome: CallRecord.Outcome, telling reason: CallSignal.HangupReason?, now: Date) -> [Action] {
        guard let call else { return [] }
        var actions: [Action] = []
        if let reason {
            // 还没接：主叫要让对方每台设备都停。
            let device = call.phase == .ringing && call.isOutgoing ? nil : call.peerDeviceID
            actions.append(.send(CallSignal(callID: call.id, body: .hangup(reason)), userID: call.peerUserID, deviceID: device))
        }
        if call.isOutgoing {
            let duration = call.connectedAt.map { max(0, now.timeIntervalSince($0)) }
            actions.append(.post(CallRecord(isVideo: call.isVideo, outcome: outcome, duration: duration), call))
        }
        finish(call.id)
        self.call = nil
        acceptedAt = nil
        lastInviteAt = nil
        return actions + [.ended(call, outcome)]
    }

    private mutating func finish(_ id: String) {
        finished.append(id)
        if finished.count > 50 { finished.removeFirst() }
    }

    private func invite(_ call: Call) -> Action {
        .send(CallSignal(callID: call.id, body: .invite(roomID: call.roomID, isVideo: call.isVideo, expiresAt: call.expiresAt)),
              userID: call.peerUserID, deviceID: nil)
    }

    /// 发给正在通话的那台设备。
    private func send(_ body: CallSignal.Body) -> Action {
        .send(CallSignal(callID: call?.id ?? "", body: body), userID: call?.peerUserID ?? "", deviceID: call?.peerDeviceID)
    }
}
