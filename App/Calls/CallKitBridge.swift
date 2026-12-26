#if os(iOS)
import AVFoundation
import BeamCore
@preconcurrency import CallKit
import Foundation

/// 系统的来电界面（CallKit）：来电、去电、静音、挂断都告诉它，音频会话由它打开。
/// 不留系统“最近通话”：那份记录会带着对方的名字同步到 iCloud。
@MainActor
final class CallKitBridge: NSObject {
    /// 用户在系统界面（锁屏、灵动岛、车载）上做的事。
    enum Event {
        case answer, end
        case mute(Bool)
        case audioReady
    }

    var onEvent: ((Event) -> Void)?
    private(set) var isAudioActive = false
    /// 系统那边的通话编号。和自己的 `call_id` 分开：两边互打合成一个时，系统界面上还是同一个。
    private var id: UUID?
    private let controller = CXCallController()
    private lazy var provider: CXProvider = {
        let configuration = CXProviderConfiguration()
        configuration.supportsVideo = true
        configuration.maximumCallGroups = 1
        configuration.maximumCallsPerCallGroup = 1
        configuration.supportedHandleTypes = [.generic]
        configuration.includesCallsInRecents = false
        configuration.ringtoneSound = CallAlert.sound
        let provider = CXProvider(configuration: configuration)
        provider.setDelegate(self, queue: nil)
        return provider
    }()

    /// 正在交给系统管。
    var isActive: Bool { id != nil }

    private func update(name: String, isVideo: Bool) -> CXCallUpdate {
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: name)
        update.localizedCallerName = name
        update.hasVideo = isVideo
        update.supportsHolding = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsDTMF = false
        return update
    }

    enum Ringing {
        case ringing
        /// 勿扰模式、专注模式不让响。
        case silenced
        /// 系统界面用不了，由 App 自己画来电页。
        case unavailable
    }

    func reportIncoming(name: String, isVideo: Bool) async -> Ringing {
        let id = UUID()
        self.id = id
        do {
            try await provider.reportNewIncomingCall(with: id, update: update(name: name, isVideo: isVideo))
            return .ringing
        } catch {
            if self.id == id { self.id = nil }
            let code = (error as? CXErrorCodeIncomingCallError)?.code
            return code == .filteredByDoNotDisturb || code == .filteredByBlockList ? .silenced : .unavailable
        }
    }

    /// 去电。正在打电话时系统会拒绝。
    func start(name: String, isVideo: Bool) async throws {
        let id = UUID()
        self.id = id
        let action = CXStartCallAction(call: id, handle: CXHandle(type: .generic, value: name))
        action.isVideo = isVideo
        do {
            try await controller.request(CXTransaction(action: action))
        } catch {
            if self.id == id { self.id = nil }
            throw error
        }
        provider.reportCall(with: id, updated: update(name: name, isVideo: isVideo))
        provider.reportOutgoingCall(with: id, startedConnectingAt: nil)
    }

    func connected(isOutgoing: Bool) {
        guard let id, isOutgoing else { return }
        provider.reportOutgoingCall(with: id, connectedAt: nil)
    }

    /// 语音、视频换了：锁屏和灵动岛上的图标跟着换。
    func update(isVideo: Bool) {
        guard let id else { return }
        let update = CXCallUpdate()
        update.hasVideo = isVideo
        provider.reportCall(with: id, updated: update)
    }

    /// 在 App 里点了静音：系统界面跟着变。
    func setMuted(_ muted: Bool) {
        guard let id else { return }
        let controller = controller
        Task { try? await controller.request(CXTransaction(action: CXSetMutedCallAction(call: id, muted: muted))) }
    }

    /// `reason` 是 nil：自己挂的。
    func finish(_ reason: CXCallEndedReason?) {
        guard let id else { return }
        self.id = nil
        if let reason {
            provider.reportCall(with: id, endedAt: nil, reason: reason)
            return
        }
        let (controller, provider) = (controller, provider)
        Task {
            do {
                try await controller.request(CXTransaction(action: CXEndCallAction(call: id)))
            } catch {
                provider.reportCall(with: id, endedAt: nil, reason: .remoteEnded)
            }
        }
    }
}

extension CallKitBridge: @preconcurrency CXProviderDelegate {
    func providerDidReset(_ provider: CXProvider) {
        id = nil
        isAudioActive = false
        onEvent?(.end)
    }

    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        onEvent?(.answer)
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        // 自己挂的已经收尾了（`finish`），只有系统界面上点的才往外说。
        if action.callUUID == id {
            id = nil
            onEvent?(.end)
        }
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        if action.callUUID == id { onEvent?(.mute(action.isMuted)) }
        action.fulfill()
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        CallAudio.activated(audioSession)
        isAudioActive = true
        onEvent?(.audioReady)
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        isAudioActive = false
        CallAudio.deactivated(audioSession)
    }
}
#endif
