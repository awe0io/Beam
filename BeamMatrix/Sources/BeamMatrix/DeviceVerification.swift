import BeamCore
import Foundation
import MatrixRustSDK
import Synchronization

// 设备验证（docs/M2.md §2.1）：SDK 的 SessionVerificationController 推来的事 → BeamCore 的 VerificationEvent。

/// 只往后推、不补发的事件流：验证的事过去了就过去了，晚订阅的人不该再收到旧请求。
final class EventRelay<Value: Sendable>: Sendable {
    private let subscribers = Mutex<[UUID: AsyncStream<Value>.Continuation]>([:])

    func subscribe() -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream<Value>.makeStream()
        let id = UUID()
        continuation.onTermination = { [weak self] _ in
            _ = self?.subscribers.withLock { $0.removeValue(forKey: id) }
        }
        subscribers.withLock { $0[id] = continuation }
        return stream
    }

    func send(_ value: Value) {
        subscribers.withLock { subscribers in
            for continuation in subscribers.values { continuation.yield(value) }
        }
    }
}

/// 挂在 SDK 验证控制器上的代理。转发自己另一台设备的请求，以及和自己有共同已加入会话的好友发来的身份核对请求。
final class VerificationDelegate: SessionVerificationControllerDelegate {
    private let ownUserID: String
    private let relay: EventRelay<VerificationEvent>
    private let canAcceptPeer: @Sendable (String) async -> Bool
    /// 取消原因要回头问控制器。控制器也持有这个代理，退出时 `detach` 断开，免得互相拉着不释放。
    private let controller: Mutex<SessionVerificationController?>
    /// 这一轮已经开始比对了（取消时看哪一段的取消原因；接受请求后要不要由这边开始比对）。
    private let sasStarted = Mutex(false)
    /// 第几轮：接受请求后延迟开始比对的任务只认它那一轮，取消后马上开的下一轮不受它干扰。
    private let round = Mutex(0)

    init(
        ownUserID: String,
        relay: EventRelay<VerificationEvent>,
        controller: SessionVerificationController,
        canAcceptPeer: @escaping @Sendable (String) async -> Bool
    ) {
        self.ownUserID = ownUserID
        self.relay = relay
        self.controller = Mutex(controller)
        self.canAcceptPeer = canAcceptPeer
    }

    var hasStartedSas: Bool { sasStarted.withLock { $0 } }

    var currentRound: Int { round.withLock { $0 } }

    /// 新的一轮开始（发起或接受请求前）。
    /// - Returns: 这一轮的编号。
    @discardableResult
    func beginFlow() -> Int {
        sasStarted.withLock { $0 = false }
        return round.withLock { round in
            round += 1
            return round
        }
    }

    /// 取消或结束：之前那一轮的延迟任务都作废。
    func endFlow() {
        round.withLock { $0 += 1 }
    }

    func detach() {
        controller.withLock { $0 = nil }
    }

    func didReceiveVerificationRequest(details: SessionVerificationRequestDetails) {
        let senderID = details.senderProfile.userId
        let trimmedSenderName = details.senderProfile.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let senderName = (trimmedSenderName?.isEmpty == false) ? trimmedSenderName : nil
        if senderID == ownUserID {
            relay.send(.request(VerificationRequest(
                flowID: details.flowId,
                senderID: senderID,
                senderName: senderName,
                deviceID: details.deviceId,
                deviceName: details.deviceDisplayName,
                isOwnDevice: true
            )))
            return
        }
        let check = canAcceptPeer
        let relay = self.relay
        let request = VerificationRequest(
            flowID: details.flowId,
            senderID: senderID,
            senderName: senderName,
            deviceID: details.deviceId,
            deviceName: details.deviceDisplayName,
            isOwnDevice: false
        )
        Task {
            guard await check(senderID) else { return }
            relay.send(.request(request))
        }
    }

    func didAcceptVerificationRequest() {
        relay.send(.accepted)
        // 我们发起的请求被另一台设备接了：由这边开始比对（对方先开始了的话 SDK 什么也不做）。
        guard let controller = controller.withLock({ $0 }) else { return }
        Task { try? await controller.startSasVerification() }
    }

    func didStartSasVerification() {
        sasStarted.withLock { $0 = true }
        relay.send(.started)
    }

    func didReceiveVerificationData(data: SessionVerificationData) {
        switch data {
        case .emojis(let emojis, _):
            relay.send(.codes(.emojis(emojis.map {
                VerificationEmoji(symbol: $0.symbol(), englishName: $0.description())
            })))
        case .decimals(let values):
            relay.send(.codes(.decimals(values)))
        }
    }

    func didFail() {
        relay.send(.failed)
    }

    func didCancel() {
        let controller = controller.withLock { $0 }
        let started = hasStartedSas
        // 比对开始后取消的看比对那段的原因，之前的看请求那段的。
        let info = (started ? controller?.sasCancelInfo() : nil) ?? controller?.requestCancelInfo() ?? controller?.sasCancelInfo()
        let reason = info.map { VerificationCancel(code: $0.cancelCode, reason: $0.reason, cancelledByUs: $0.cancelledByUs) }
        relay.send(.cancelled(reason ?? .other("")))
    }

    func didFinish() {
        relay.send(.finished)
    }
}

/// 这台设备的验证状态变了。
final class VerificationStateUpdates: VerificationStateListener {
    private let handler: @Sendable (VerificationState) -> Void

    init(_ handler: @escaping @Sendable (VerificationState) -> Void) {
        self.handler = handler
    }

    func onUpdate(status: VerificationState) {
        handler(status)
    }
}

extension DeviceVerification {
    init(_ state: VerificationState) {
        switch state {
        case .unknown: self = .unknown
        case .verified: self = .verified
        case .unverified: self = .unverified
        }
    }
}
