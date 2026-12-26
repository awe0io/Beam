#if os(iOS)
import AVFoundation
import BeamCore
@preconcurrency import WebRTC

/// 一次通话的媒体：协商、断了重连、摄像头。信令交给外面发。
@MainActor
final class CallMedia {
    enum State {
        case connected
        /// 断了，正在重连。
        case reconnecting
        /// 重连不上，放弃。
        case lost
    }

    /// 断了多久还没连回来就算了。
    private static let recoveryTime: Duration = .seconds(20)

    private let link: PeerLink
    private let isOffering: Bool
    private let send: (CallSignal.Body) -> Void
    private let onState: (State) -> Void
    private let inbox: AsyncStream<CallSignal.Body>
    private let inboxContinuation: AsyncStream<CallSignal.Body>.Continuation
    private var tasks: [Task<Void, Never>] = []
    private var recovery: Task<Void, Never>?
    /// 攒一小会儿一起发，不一个地址一条消息。
    private var outgoingCandidates: [CallSignal.IceCandidate] = []
    private var flush: Task<Void, Never>?
    /// 对方的描述还没到就先来了的地址。
    private var earlyCandidates: [CallSignal.IceCandidate] = []

    private lazy var capturer = RTCCameraVideoCapturer(delegate: link.videoSource)
    private(set) var isFrontCamera = true
    private var isCapturing = false

    var localVideo: RTCVideoTrack { link.videoTrack }
    var remoteVideo: RTCVideoTrack? { link.remoteVideoTrack }

    init(
        relay: CallRelay?, relayOnly: Bool, isOffering: Bool,
        send: @escaping (CallSignal.Body) -> Void, onState: @escaping (State) -> Void
    ) throws {
        link = try PeerLink(relay: relay, relayOnly: relayOnly)
        self.isOffering = isOffering
        self.send = send
        self.onState = onState
        (inbox, inboxContinuation) = AsyncStream.makeStream()
        link.videoTrack.isEnabled = false
    }

    func start() {
        tasks.append(Task { [weak self, events = link.events] in
            for await event in events { self?.handle(event) }
        })
        // 一件一件按先后来：设对方的描述、回答、加地址不能交错。
        tasks.append(Task { [weak self, inbox, isOffering] in
            if isOffering { await self?.offer(restarting: false) }
            for await body in inbox { await self?.apply(body) }
        })
    }

    func receive(_ body: CallSignal.Body) {
        inboxContinuation.yield(body)
    }

    func close() {
        tasks.forEach { $0.cancel() }
        recovery?.cancel()
        flush?.cancel()
        inboxContinuation.finish()
        if isCapturing { capturer.stopCapture() }
        isCapturing = false
        link.close()
    }

    var isMuted = false {
        didSet { link.audioTrack.isEnabled = !isMuted }
    }

    // MARK: 协商

    private func offer(restarting: Bool) async {
        guard let sdp = try? await link.offer(restarting: restarting), !Task.isCancelled else { return }
        send(.offer(sdp: sdp))
    }

    private func apply(_ body: CallSignal.Body) async {
        switch body {
        case .offer(let sdp):
            guard !isOffering, let answer = try? await link.answer(to: sdp), !Task.isCancelled else { return }
            send(.answer(sdp: answer))
            addEarlyCandidates()
        case .answer(let sdp):
            guard isOffering else { return }
            try? await link.accept(answer: sdp)
            addEarlyCandidates()
        case .candidates(let candidates):
            if link.hasRemoteDescription { link.add(candidates) } else { earlyCandidates += candidates }
        case .restart:
            if isOffering { await offer(restarting: true) }
        default: break
        }
    }

    private func addEarlyCandidates() {
        guard link.hasRemoteDescription, !earlyCandidates.isEmpty else { return }
        link.add(earlyCandidates)
        earlyCandidates = []
    }

    private func handle(_ event: PeerLink.Event) {
        switch event {
        case .candidate(let candidate):
            outgoingCandidates.append(candidate)
            guard flush == nil else { return }
            flush = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled, let self else { return }
                self.flush = nil
                self.send(.candidates(self.outgoingCandidates))
                self.outgoingCandidates = []
            }
        case .connected:
            recovery?.cancel()
            recovery = nil
            onState(.connected)
        case .disconnected: recover(after: .seconds(2))
        case .failed: recover(after: .zero)
        }
    }

    /// 断了：先等一下（多半自己就好了），没好就重新找路，每 5 秒再试一次。
    private func recover(after delay: Duration) {
        guard recovery == nil else { return }
        onState(.reconnecting)
        recovery = Task { [weak self] in
            let deadline = ContinuousClock.now + Self.recoveryTime
            try? await Task.sleep(for: delay)
            while !Task.isCancelled, ContinuousClock.now < deadline {
                guard let self else { return }
                if self.isOffering { self.receive(.restart) } else { self.send(.restart) }
                try? await Task.sleep(for: .seconds(5))
            }
            if !Task.isCancelled { self?.onState(.lost) }
        }
    }

    // MARK: 摄像头

    /// 打开、关掉自己的摄像头。返回开成了没有。
    @discardableResult
    func setCamera(on: Bool) -> Bool {
        guard on else {
            link.videoTrack.isEnabled = false
            if isCapturing { capturer.stopCapture() }
            isCapturing = false
            return true
        }
        guard startCapture() else { return false }
        link.videoTrack.isEnabled = true
        return true
    }

    func flipCamera() {
        guard isCapturing else { return }
        isFrontCamera.toggle()
        if !startCapture() { isFrontCamera.toggle() }
    }

    private func startCapture() -> Bool {
        let devices = RTCCameraVideoCapturer.captureDevices()
        guard let device = devices.first(where: { $0.position == (isFrontCamera ? .front : .back) }) ?? devices.first,
              let format = Self.format(for: device) else { return false }
        let fps = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 30
        capturer.startCapture(with: device, format: format, fps: Int(min(30, fps)))
        isCapturing = true
        return true
    }

    /// 最接近 1280×720 的：再大手机上看不出来，还更费电、费流量。
    private static func format(for device: AVCaptureDevice) -> AVCaptureDevice.Format? {
        RTCCameraVideoCapturer.supportedFormats(for: device).min { distance($0) < distance($1) }
    }

    private static func distance(_ format: AVCaptureDevice.Format) -> Int32 {
        let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        return abs(size.width - 1280) + abs(size.height - 720)
    }
}

/// 通话的声音：交给 CallKit 开关（`useManualAudio`），这里只管设成什么、从哪出声。
@MainActor
enum CallAudio {
    /// 不是手机自带的听筒、扬声器（蓝牙耳机、有线耳机、车载）。
    static var hasExternalOutput: Bool {
        let session = AVAudioSession.sharedInstance()
        let builtIn: Set<AVAudioSession.Port> = [.builtInReceiver, .builtInSpeaker, .builtInMic]
        return session.currentRoute.outputs.contains { !builtIn.contains($0.portType) }
            || (session.availableInputs ?? []).contains { !builtIn.contains($0.portType) }
    }

    static var isOnSpeaker: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .builtInSpeaker }
    }

    /// 接听、拨出之前设好；真正打开由系统来（`activated`）。
    static func prepare() {
        let session = RTCAudioSession.sharedInstance()
        session.useManualAudio = true
        session.isAudioEnabled = false
        let configuration = RTCAudioSessionConfiguration.webRTC()
        configuration.category = AVAudioSession.Category.playAndRecord.rawValue
        // 视频也用 voiceChat：videoChat 一直往扬声器走，关不掉。要扬声器时另外设（`setSpeaker`）。
        configuration.categoryOptions = [.allowBluetoothHFP]
        configuration.mode = AVAudioSession.Mode.voiceChat.rawValue
        RTCAudioSessionConfiguration.setWebRTC(configuration)
        session.lockForConfiguration()
        defer { session.unlockForConfiguration() }
        try? session.setConfiguration(configuration)
    }

    static func activated(_ audioSession: AVAudioSession) {
        RTCAudioSession.sharedInstance().audioSessionDidActivate(audioSession)
    }

    static func deactivated(_ audioSession: AVAudioSession) {
        RTCAudioSession.sharedInstance().audioSessionDidDeactivate(audioSession)
        RTCAudioSession.sharedInstance().isAudioEnabled = false
    }

    /// 开始收声、出声。
    static func enable() {
        RTCAudioSession.sharedInstance().isAudioEnabled = true
    }

    /// 没有系统来电界面时（它报错了）自己开关。
    static func setActiveManually(_ active: Bool) {
        let session = RTCAudioSession.sharedInstance()
        session.lockForConfiguration()
        defer { session.unlockForConfiguration() }
        try? session.setActive(active)
    }

    static func setSpeaker(_ on: Bool) {
        let session = RTCAudioSession.sharedInstance()
        session.lockForConfiguration()
        defer { session.unlockForConfiguration() }
        try? session.overrideOutputAudioPort(on ? .speaker : .none)
    }
}
#endif
