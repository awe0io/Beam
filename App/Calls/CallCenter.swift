#if os(iOS)
import AVFoundation
import BeamCore
import CallKit
import Observation
import UIKit
@preconcurrency import WebRTC

/// 一对一通话（docs/CALLS.md）：把状态机（`CallMachine`）、信令、系统来电界面、媒体接在一起，界面只看这里。
@MainActor @Observable
final class CallCenter {
    static let shared = CallCenter()

    static let relayOnlyKey = "callsRelayOnly"
    /// “隐私和安全”里的开关：只走转发服务器，不让对方知道自己的网络地址。
    static var relayOnly: Bool { UserDefaults.standard.bool(forKey: relayOnlyKey) }

    /// 现在的通话。打完以后还留一小会儿，好让人看清结果（`result`）。
    private(set) var call: Call?
    /// 打完了：为什么（“对方没接”）。
    private(set) var result: String?
    /// 通话页铺满；收起来是一颗小浮标。
    var isExpanded = true
    /// 浮标在屏幕上的位置：收起来以后只有这一块接点按（`CallWindow`）。
    @ObservationIgnored var bubbleFrame = CGRect.zero
    /// 来电时系统界面用不了，自己画接听和拒接。
    private(set) var showsAnswerButtons = false

    private(set) var isMuted = false
    private(set) var isOnSpeaker = false
    private(set) var hasExternalOutput = false
    private(set) var isCameraOn = false
    private(set) var isFrontCamera = true
    private(set) var isRemoteCameraOn = false
    private(set) var isReconnecting = false
    private(set) var localVideo: RTCVideoTrack?
    private(set) var remoteVideo: RTCVideoTrack?

    /// 对方的名字、头像，画通话页用。
    private(set) var peer: RoomSummary?
    /// 聊天列表里还没有这个聊天时，另外问来的名字。
    private var memberName: String?

    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var transport: (any CallTransport)?
    @ObservationIgnored private var machine: CallMachine?
    @ObservationIgnored private var signals: Task<Void, Never>?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private let kit = CallKitBridge()
    @ObservationIgnored private var media: CallMedia?
    /// 媒体还没建好就先到的（建之前要问服务器拿转发的账号）。
    @ObservationIgnored private var earlyMedia: [CallSignal.Body] = []
    @ObservationIgnored private var relay: Task<CallRelay?, Never>?
    /// 信令一条接一条发，前后不颠倒；写进聊天的另排一队，慢了不拖住信令。
    @ObservationIgnored private let signalQueue = CallOutbox()
    @ObservationIgnored private let postQueue = CallOutbox()
    /// 想从扬声器出声（视频默认、用户点了）。
    @ObservationIgnored private var wantsSpeaker = false
    /// 没有系统来电界面，音频是自己打开的。
    @ObservationIgnored private var activatedManually = false
    @ObservationIgnored private var tone: AVAudioPlayer?
    @ObservationIgnored private var background: BackgroundTime?
    @ObservationIgnored private var closing: Task<Void, Never>?
    /// 退到后台时摄像头开着：回来再打开。
    @ObservationIgnored private var resumesCamera = false
    /// 正在准备拨出（核对对方、等权限）的那次。
    @ObservationIgnored private var placing: UUID?
    @ObservationIgnored private var hadUnread = false

    private init() {
        kit.onEvent = { [weak self] in self?.handle($0) }
        let center = NotificationCenter.default
        _ = center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { CallCenter.shared.refreshRoute() }
        }
        _ = center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { CallCenter.shared.enteredBackground() }
        }
        _ = center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { CallCenter.shared.leftBackground() }
        }
    }

    /// 正在通话（包括响铃）：退到后台不能停同步。
    var isBusy: Bool { machine?.call != nil || placing != nil }

    /// 要不要画通话页（或浮标）。响着的来电由系统界面管，不画。
    var isShown: Bool {
        guard let call else { return false }
        return call.isOutgoing || call.phase != .ringing || showsAnswerButtons
    }

    /// 通话页要不要画自己和对方的画面。
    var showsVideo: Bool { isCameraOn || isRemoteCameraOn }

    // MARK: 跟着登录走

    func start(app: AppModel, service: any ChatService, credentials: MatrixCredentials) {
        guard let transport = service as? any CallTransport else { return }
        stop()
        self.app = app
        self.transport = transport
        machine = CallMachine(userID: credentials.userID, deviceID: credentials.deviceID)
        signals = Task { [weak self] in
            for await received in transport.callSignals() { self?.receive(received) }
        }
    }

    /// 退出登录、换了聊天服务：正在打的断掉。
    func stop() {
        // 还在准备拨出的也要收：系统那边可能已经登记了。
        if isBusy { hangUp() }
        signals?.cancel()
        signals = nil
        machine = nil
        transport = nil
        if call != nil { dismiss() }
    }

    // MARK: 打、接、挂

    /// 能不能从这个聊天里打。
    func canPlace(in room: RoomSummary?) -> Bool {
        guard let room else { return false }
        return transport != nil && room.isDirect && room.membership == .joined && room.directUserID != nil
    }

    /// 打给这个聊天里的人。正在和这个人通话就回到通话页。
    func place(in roomID: String, isVideo: Bool) {
        if isBusy {
            if call?.roomID == roomID { isExpanded = true }
            return
        }
        guard let app, let transport, let machine, let room = app.rooms.first(where: { $0.id == roomID }), canPlace(in: room),
              let userID = room.directUserID else { return }
        let id = UUID()
        placing = id
        begin(room: room, isVideo: isVideo)
        // 先画出来，核对过了再真的拨。
        var draft = machine
        _ = draft.place(id: id.uuidString, roomID: roomID, to: userID, isVideo: isVideo, now: .now)
        call = draft.call
        isExpanded = true
        Task {
            guard await allowed(isVideo: isVideo, isCurrent: { self.placing == id }), placing == id else { return }
            CallAudio.prepare()
            do {
                try await kit.start(name: displayName, isVideo: isVideo)
            } catch {
                return fail(String(localized: "现在打不了，可能正在打别的电话"), placing: id)
            }
            let canCall = await transport.canCall(userID, in: roomID)
            guard placing == id else { return }
            guard canCall else { return fail(String(localized: "现在打不了，请稍后再试"), placing: id) }
            placing = nil
            if isVideo { setCamera(on: true) }
            run(self.machine?.place(id: id.uuidString, roomID: roomID, to: userID, isVideo: isVideo, now: .now) ?? [])
        }
    }

    func answer() {
        guard let call = machine?.call, !call.isOutgoing, call.phase == .ringing else { return }
        showsAnswerButtons = false
        isExpanded = true
        CallAudio.prepare()
        if !kit.isActive {
            activatedManually = true
            CallAudio.setActiveManually(true)
        }
        Task {
            // 权限以前问过的马上就有结果；第一次接听时系统会弹出来问。
            guard await allowed(isVideo: call.isVideo, isCurrent: { self.machine?.call?.id == call.id }) else { return }
            guard self.machine?.call?.id == call.id else { return }
            run(self.machine?.accept(now: .now) ?? [])
            if call.isVideo { setCamera(on: true) }
        }
    }

    func hangUp() {
        if placing != nil {
            placing = nil
            kit.finish(nil)
            return dismiss()
        }
        // 先告诉系统是自己挂的，再收尾。
        guard machine?.call != nil else { return }
        kit.finish(nil)
        run(machine?.hangUp(now: .now) ?? [])
    }

    // MARK: 通话中

    func toggleMute() {
        applyMute(!isMuted)
        kit.setMuted(isMuted)
    }

    private func applyMute(_ muted: Bool) {
        isMuted = muted
        media?.isMuted = muted
    }

    func toggleSpeaker() {
        wantsSpeaker = !isOnSpeaker
        CallAudio.setSpeaker(wantsSpeaker)
        refreshRoute()
    }

    /// 语音通话里开摄像头就成了视频；对方看不看得到由对方那边的界面决定。
    func toggleCamera() {
        if isCameraOn { return setCamera(on: false) }
        let id = call?.id
        Task {
            let isAllowed = await AVCaptureDevice.requestAccess(for: .video)
            // 问的时候那次通话完了：别把新来的那个的摄像头打开。
            guard isBusy, call?.id == id else { return }
            guard isAllowed else {
                app?.callNotice = String(localized: "没有相机权限。在系统设置里允许 Beam 使用相机，就能开视频。")
                return
            }
            setCamera(on: true)
            if !isOnSpeaker, !hasExternalOutput { toggleSpeaker() }
        }
    }

    func flipCamera() {
        media?.flipCamera()
        isFrontCamera = media?.isFrontCamera ?? true
    }

    private func setCamera(on: Bool) {
        isCameraOn = on
        guard let media else { return refreshProximity() }
        if !media.setCamera(on: on) { isCameraOn = false }
        localVideo = isCameraOn ? media.localVideo : nil
        if let call = machine?.call, call.phase != .ringing, let device = call.peerDeviceID {
            send(CallSignal(callID: call.id, body: .camera(isOn: isCameraOn)), to: call.peerUserID, deviceID: device)
        }
        kit.update(isVideo: showsVideo)
        refreshProximity()
    }

    // MARK: 状态机

    private func receive(_ received: ReceivedCallSignal) {
        guard let machine, machine.wants(received.signal, now: .now) else { return }
        guard case .invite(let roomID, _, _) = received.signal.body else {
            return run(self.machine?.receive(received.signal, from: received.from, now: .now) ?? [])
        }
        guard let transport else { return }
        Task {
            // 不是好友、拉黑了、身份有变化的：不响，也不回话。
            guard await transport.canCall(received.from.userID, in: roomID), self.transport === transport else { return }
            // 自己正准备打给他，他先打来了：接他的。
            if placing != nil, call?.peerUserID == received.from.userID {
                placing = nil
                kit.finish(.answeredElsewhere)
            } else if placing != nil {
                return
            }
            run(self.machine?.receive(received.signal, from: received.from, now: .now) ?? [])
        }
    }

    private func run(_ actions: [CallMachine.Action]) {
        guard let machine else { return }
        if let current = machine.call { call = current }
        for action in actions {
            switch action {
            case .send(let signal, let userID, let deviceID): send(signal, to: userID, deviceID: deviceID)
            case .ring(let call): ring(call)
            case .wake(let call):
                postQueue.add(transport) { try await $0.wake(callID: call.id, isVideo: call.isVideo, in: call.roomID) }
            case .post(let record, let call):
                postQueue.add(transport) { try await $0.post(record, callID: call.id, in: call.roomID) }
            case .startMedia(let call, let isOffering): startMedia(call, isOffering: isOffering)
            case .media(let body):
                if case .camera(let isOn) = body {
                    isRemoteCameraOn = isOn
                    kit.update(isVideo: showsVideo)
                    refreshProximity()
                } else if let media {
                    media.receive(body)
                } else {
                    earlyMedia.append(body)
                }
            case .ended(let call, let outcome): ended(call, outcome)
            }
        }
        if machine.call != nil { tick() }
    }

    private func tick() {
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.machine?.call != nil else { break }
                self.run(self.machine?.tick(now: .now) ?? [])
            }
            // 期间又开始了新的一次：那次用自己的。
            if !Task.isCancelled { self?.ticker = nil }
        }
    }

    private func ring(_ call: Call) {
        // 列表里还没同步出来的也照样响，名字另外去问。
        begin(room: app?.rooms.first { $0.id == call.roomID }, isVideo: call.isVideo)
        PushNotifications.shared.removeRinging(roomID: call.roomID)
        Task {
            if peer == nil {
                let name = await transport?.memberName(call.peerUserID, in: call.roomID)
                guard machine?.call?.id == call.id else { return }
                memberName = name
            }
            let ringing = await kit.reportIncoming(name: displayName, isVideo: call.isVideo)
            guard machine?.call?.id == call.id else { return kit.finish(.remoteEnded) }
            switch ringing {
            // 勿扰模式里不响、不弹，等对方那边到时间，留一条未接。
            case .ringing, .silenced: break
            case .unavailable:
                showsAnswerButtons = true
                isExpanded = true
            }
        }
    }

    private func startMedia(_ call: Call, isOffering: Bool) {
        stopTone()
        Task {
            let relay = await relay?.value
            guard machine?.call?.id == call.id, media == nil else { return }
            guard relay != nil || !Self.relayOnly else {
                result = String(localized: "连不上转发服务器")
                return run(machine?.mediaFailed(now: .now) ?? [])
            }
            do {
                let media = try CallMedia(
                    relay: relay, relayOnly: Self.relayOnly, isOffering: isOffering,
                    send: { [weak self] body in
                        guard let self, let call = self.machine?.call, let device = call.peerDeviceID else { return }
                        self.send(CallSignal(callID: call.id, body: body), to: call.peerUserID, deviceID: device)
                    },
                    onState: { [weak self] in self?.mediaChanged($0) })
                self.media = media
                media.isMuted = isMuted
                media.start()
                earlyMedia.forEach(media.receive)
                earlyMedia = []
                if isCameraOn { setCamera(on: true) }
                if kit.isAudioActive || activatedManually { enableAudio() }
            } catch {
                run(machine?.mediaFailed(now: .now) ?? [])
            }
        }
    }

    private func mediaChanged(_ state: CallMedia.State) {
        switch state {
        case .connected:
            isReconnecting = false
            if machine?.call?.phase == .connecting {
                machine?.mediaConnected(now: .now)
                call = machine?.call
                kit.connected(isOutgoing: call?.isOutgoing ?? false)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            remoteVideo = media?.remoteVideo
            applySpeaker()
        case .reconnecting:
            isReconnecting = machine?.call?.connectedAt != nil
        case .lost:
            run(machine?.mediaFailed(now: .now) ?? [])
        }
    }

    // MARK: 开始、收尾

    private func begin(room: RoomSummary?, isVideo: Bool) {
        closing?.cancel()
        closing = nil
        resetMedia()
        result = nil
        peer = room
        memberName = nil
        hadUnread = room?.hasUnread ?? false
        showsAnswerButtons = false
        isOnSpeaker = isVideo
        wantsSpeaker = isVideo
        isRemoteCameraOn = false
        VoicePlayer.shared.stop()
        NotificationCenter.default.post(name: .callWillStart, object: nil)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        // 响铃时声音还没打开，切到后台靠这段时间撑着。
        background?.end()
        background = BackgroundTime(name: "Beam.call")
        // 只问自己的服务器，不会让对方知道什么；早点问好，接通快一些。
        let transport = transport
        relay = Task {
            for attempt in 0..<2 {
                if attempt > 0 { try? await Task.sleep(for: .seconds(1)) }
                if let relay = try? await transport?.relayServers() { return relay }
            }
            return nil
        }
    }

    private func ended(_ call: Call, _ outcome: CallRecord.Outcome) {
        let isElsewhere = !call.isOutgoing && call.connectedAt == nil && outcome == .answered
        kit.finish(isElsewhere ? .answeredElsewhere : Self.reason(outcome))
        self.call = call
        let quiet = !call.isOutgoing && call.phase == .ringing
        if result == nil { result = Self.text(call, outcome) }
        if call.isOutgoing, [.missed, .declined, .busy, .failed].contains(outcome) {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
        resetMedia()
        if !call.isOutgoing, call.connectedAt != nil { markReadSoon(call.roomID) }
        // 没接的来电、收起来的：不停留。
        if quiet || !isExpanded { return dismiss() }
        closing = Task {
            try? await Task.sleep(for: .seconds(outcome == .answered ? 1 : 2))
            if !Task.isCancelled { dismiss() }
        }
    }

    private func fail(_ text: String, placing id: UUID) {
        guard placing == id else { return }
        placing = nil
        kit.finish(.failed)
        resetMedia()
        result = text
        closing = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { dismiss() }
        }
    }

    /// 通话页收走，剩下的都放开。
    private func dismiss() {
        closing?.cancel()
        closing = nil
        resetMedia()
        call = nil
        result = nil
        peer = nil
        showsAnswerButtons = false
        // 最后几条（挂断、记录）发完再放开后台时间；人已经不在 App 里了就照常停同步。
        let (signal, post, background) = (signalQueue.last, postQueue.last, background)
        self.background = nil
        Task {
            await signal?.value
            await post?.value
            background?.end()
            if !isBusy { await app?.callEnded() }
        }
    }

    private func resetMedia() {
        ticker?.cancel()
        ticker = nil
        stopTone()
        media?.close()
        media = nil
        earlyMedia = []
        relay = nil
        localVideo = nil
        remoteVideo = nil
        isMuted = false
        isCameraOn = false
        isFrontCamera = true
        isReconnecting = false
        resumesCamera = false
        if activatedManually { CallAudio.setActiveManually(false) }
        activatedManually = false
        UIDevice.current.isProximityMonitoringEnabled = false
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// 接过的电话会在聊天里留一条记录：打之前没有未读，就别让它变成未读。
    private func markReadSoon(_ roomID: String) {
        guard !hadUnread else { return }
        Task { [weak app] in
            for _ in 0..<10 {
                try? await Task.sleep(for: .seconds(1))
                guard let app, let room = app.rooms.first(where: { $0.id == roomID }) else { return }
                guard room.hasUnread else { continue }
                guard room.unreadCount == 1 else { return }
                // 只有这一条记录才替人读掉；是通话中发来的消息就留着，等它变成两条也不动。
                guard room.lastMessageIsCall, !room.lastMessageIsOwn else { continue }
                try? await app.changeRoom(roomID, { $0.markRead(upTo: room.lastActivity) }, send: {
                    try await $0.setRead(roomID: roomID, true, publicly: ReadReceipts.sendsPublicly)
                })
                return
            }
        }
    }

    // MARK: 权限、名字、发送

    /// 麦克风（视频还有相机）权限。没给就结束，说清去哪开。
    /// 问的时候那次通话可能已经完了、又来了新的（`isCurrent`）：不碰新的那个。
    private func allowed(isVideo: Bool, isCurrent: () -> Bool) async -> Bool {
        let microphone = await AVAudioApplication.requestRecordPermission()
        let camera = isVideo ? await AVCaptureDevice.requestAccess(for: .video) : true
        guard !(microphone && camera) else { return true }
        guard isCurrent() else { return false }
        app?.callNotice = microphone
            ? String(localized: "没有相机权限。在系统设置里允许 Beam 使用相机，就能开视频。")
            : String(localized: "没有麦克风权限。在系统设置里允许 Beam 使用麦克风，就能通话。")
        hangUp()
        return false
    }

    /// 系统来电界面上写的名字。锁着应用时不写是谁（和通知一样）。
    private var displayName: String {
        AppLock.shared.isLocked ? "Beam" : peerName
    }

    var peerName: String {
        if let name = peer?.name, !name.isEmpty { return name }
        // 名字问不到就写 Beam：账户 ID 只在对方的主页上写。
        return memberName ?? "Beam"
    }

    private func send(_ signal: CallSignal, to userID: String, deviceID: String?) {
        signalQueue.add(transport) { try await $0.send(signal, to: userID, deviceID: deviceID) }
    }

    // MARK: 系统界面、声音、前后台

    private func handle(_ event: CallKitBridge.Event) {
        switch event {
        case .answer: answer()
        case .end:
            if placing != nil {
                placing = nil
                dismiss()
            } else {
                run(machine?.hangUp(now: .now) ?? [])
            }
        case .mute(let muted): applyMute(muted)
        case .audioReady:
            if media != nil { enableAudio() } else if call?.isOutgoing == true { startTone() }
            applySpeaker()
        }
    }

    private func enableAudio() {
        CallAudio.enable()
        applySpeaker()
    }

    /// 打开声音、接通时系统可能把出声的地方改回听筒，再设一次。连着耳机就用耳机。
    private func applySpeaker() {
        if wantsSpeaker, !CallAudio.hasExternalOutput { CallAudio.setSpeaker(true) }
        refreshRoute()
    }

    /// 等对方接的时候的“嘟——”。
    private func startTone() {
        guard tone == nil, result == nil, let url = Bundle.main.url(forResource: "ringback", withExtension: "caf"),
              let player = try? AVAudioPlayer(contentsOf: url) else { return }
        player.numberOfLoops = -1
        player.volume = 0.6
        player.play()
        tone = player
    }

    private func stopTone() {
        tone?.stop()
        tone = nil
    }

    private func refreshRoute() {
        guard isBusy, kit.isAudioActive || media != nil else { return }
        isOnSpeaker = CallAudio.isOnSpeaker
        hasExternalOutput = CallAudio.hasExternalOutput
        // 耳机拔了、摘了：视频通话回到扬声器。
        if wantsSpeaker, !hasExternalOutput, !isOnSpeaker { CallAudio.setSpeaker(true) }
        refreshProximity()
    }

    /// 语音走听筒时贴着耳朵就黑屏；看画面时不让屏幕自己暗。
    private func refreshProximity() {
        UIDevice.current.isProximityMonitoringEnabled = isBusy && !showsVideo && !isOnSpeaker && !hasExternalOutput
        UIApplication.shared.isIdleTimerDisabled = isBusy && showsVideo
    }

    /// 后台用不了摄像头：停掉，声音继续。
    private func enteredBackground() {
        guard isCameraOn, media != nil else { return }
        setCamera(on: false)
        resumesCamera = true
    }

    private func leftBackground() {
        guard resumesCamera else { return }
        resumesCamera = false
        setCamera(on: true)
    }

    private static func reason(_ outcome: CallRecord.Outcome) -> CXCallEndedReason {
        switch outcome {
        case .missed: .unanswered
        case .failed: .failed
        default: .remoteEnded
        }
    }

    private static func text(_ call: Call, _ outcome: CallRecord.Outcome) -> String {
        switch outcome {
        case .answered: String(localized: "通话结束")
        case .cancelled where !call.isOutgoing: String(localized: "对方已取消")
        case .cancelled: String(localized: "已取消")
        default: CallRecord(isVideo: call.isVideo, outcome: outcome).title(isOwn: call.isOutgoing)
        }
    }
}

/// 排着队发，一条发完再发下一条。网断了再试两次（换网络的时候正好要发重连的信令）。
@MainActor
private final class CallOutbox {
    private(set) var last: Task<Void, Never>?

    func add(_ transport: (any CallTransport)?, _ work: @escaping @Sendable (any CallTransport) async throws -> Void) {
        guard let transport else { return }
        let previous = last
        last = Task {
            await previous?.value
            for attempt in 0..<3 {
                if attempt > 0 { try? await Task.sleep(for: .seconds(attempt)) }
                do { return try await work(transport) } catch {}
            }
        }
    }
}

extension Notification.Name {
    /// 要开始通话了：正在录的语音停下。
    static let callWillStart = Notification.Name("Beam.callWillStart")
}
#endif
