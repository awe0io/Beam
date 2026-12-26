import AVFoundation
import BeamCore
import Observation
#if os(iOS)
import UIKit
#endif

/// 录一段语音消息：点一下开始，再决定发还是删（docs/RICH_MESSAGES.md“语音消息”）。
/// 切到后台、来电话、到了最长时间就停下，录好的留着。
@MainActor @Observable
final class VoiceRecorder {
    enum Phase: Equatable {
        case idle
        /// 在等麦克风权限、打开麦克风。
        case starting
        case recording
        /// 停了，录好的留着等人决定。
        case stopped
    }

    private(set) var phase: Phase = .idle
    private(set) var duration: TimeInterval = 0
    /// 每 0.05 秒的音量（0…1），画波形、随消息发出去。
    private(set) var levels: [Float] = []

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var url: URL?
    #if os(iOS)
    @ObservationIgnored private var hasSession = false
    #endif
    @ObservationIgnored private var meter: Task<Void, Never>?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    /// 每次开始、删掉加一：等权限的时候人已经走了，回来就不录了。
    @ObservationIgnored private var generation = 0

    var isActive: Bool { phase != .idle }
    var isLongEnough: Bool { duration >= VoiceNote.minDuration }

    /// 返回 nil 是开始了（或者等权限时又不要了），否则是一句给人看的原因。
    func start() async -> String? {
        guard phase == .idle else { return nil }
        guard !VoicePlayer.isInCall else { return Self.inCall }
        generation += 1
        let current = generation
        phase = .starting
        VoicePlayer.shared.stop()
        let isAllowed = await AVAudioApplication.requestRecordPermission()
        guard current == generation else { return nil }
        guard isAllowed else {
            phase = .idle
            return String(localized: "没有麦克风权限。在系统设置里允许 Beam 使用麦克风，就能发语音。")
        }
        // 等权限的时候来了电话。
        guard !VoicePlayer.isInCall else {
            phase = .idle
            return Self.inCall
        }
        do {
            #if os(iOS)
            try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try AVAudioSession.sharedInstance().setActive(true)
            hasSession = true
            #endif
            let file = try OutgoingFiles.stagingFolder().appending(path: "Voice message.m4a")
            url = file
            let recorder = try AVAudioRecorder(url: file, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 64_000,
            ])
            recorder.isMeteringEnabled = true
            guard recorder.record() else { throw CocoaError(.featureUnsupported) }
            self.recorder = recorder
        } catch {
            discard()
            return String(localized: "麦克风打不开，可能正被别的 App 用着。")
        }
        duration = 0
        levels = []
        phase = .recording
        observe()
        meter = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled, let self else { return }
                self.measure()
            }
        }
        return nil
    }

    private func measure() {
        guard phase == .recording, let recorder else { return }
        // 系统自己停的（来电话、别的 App 抢了麦克风）：留着录好的。
        guard recorder.isRecording else { return stop() }
        recorder.updateMeters()
        duration = recorder.currentTime
        levels.append(VoiceNote.level(decibels: recorder.averagePower(forChannel: 0)))
        if duration >= VoiceNote.maxDuration { stop() }
    }

    /// 停下，录好的留着。还在等权限就当没开始。
    func stop() {
        switch phase {
        case .idle, .stopped: return
        case .starting: discard()
        case .recording:
            // 停了以后 currentTime 归零：先记下。系统停的那种已经是 0，用刚才量到的。
            if let time = recorder?.currentTime, time > duration { duration = time }
            recorder?.stop()
            release()
            phase = .stopped
        }
    }

    func discard() {
        generation += 1
        recorder?.stop()
        release()
        if let url { OutgoingFiles.discard(OutgoingFile(url: url, kind: .audio, filename: url.lastPathComponent, mimeType: Self.mimeType, size: nil)) }
        reset()
    }

    /// 停下，交出要发的文件；太短、没录成的是 nil（顺手删掉）。
    func take() -> OutgoingFile? {
        stop()
        guard phase == .stopped, isLongEnough, let url,
              let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 0 else {
            discard()
            return nil
        }
        let file = OutgoingFile(url: url, kind: .audio, filename: url.lastPathComponent, mimeType: Self.mimeType,
                                size: Int64(size), duration: duration, waveform: VoiceNote.waveform(levels))
        reset()
        return file
    }

<<<<<<< HEAD
    /// 交出去的没发成：放回来，和刚录好一样等人决定。已经在录别的、不是录音的不收。
    func restore(_ file: OutgoingFile) -> Bool {
        guard phase == .idle, let waveform = file.waveform else { return false }
        url = file.url
        levels = waveform
        duration = file.duration ?? 0
        phase = .stopped
        return true
    }

=======
    private static var inCall: String { String(localized: "正在通话，打完再录语音。") }
>>>>>>> f43d0f0 (通话：按审查意见补五处)
    private static let mimeType = "audio/mp4"

    private func reset() {
        url = nil
        levels = []
        duration = 0
        phase = .idle
    }

    private func release() {
        meter?.cancel()
        meter = nil
        recorder = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        #if os(iOS)
        // 让别的 App 接着放音乐。
        guard hasSession else { return }
        hasSession = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    private func observe() {
        #if os(iOS)
        for name in [AVAudioSession.interruptionNotification, UIApplication.didEnterBackgroundNotification, .callWillStart] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
            })
        }
        #endif
    }
}
