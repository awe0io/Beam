import AVFoundation
import BeamCore
import Observation
#if os(iOS)
import UIKit
#endif

/// 放语音消息：全 App 同一时间只放一条。离开会话、切到后台、上锁就停（docs/RICH_MESSAGES.md“语音消息”）。
@MainActor @Observable
final class VoicePlayer {
    static let shared = VoicePlayer()

    /// 正在放（或者暂停着）的是哪条消息。
    private(set) var messageID: String?
    private(set) var isPlaying = false

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var delegate: PlayerDelegate?

    private init() {
        #if os(iOS)
        let center = NotificationCenter.default
        for name in [UIApplication.didEnterBackgroundNotification, AVAudioSession.interruptionNotification] {
            _ = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { VoicePlayer.shared.pause() }
            }
        }
        // 拔了耳机：停下，不外放出来。
        _ = center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { note in
            let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            guard reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            MainActor.assumeIsolated { VoicePlayer.shared.pause() }
        }
        #endif
    }

    /// 正在通话：声音归通话管，不放也不录，不然会把通话的麦克风关掉。
    static var isInCall: Bool {
        #if os(iOS)
        CallCenter.shared.isBusy
        #else
        false
        #endif
    }

    var currentTime: TimeInterval { player?.currentTime ?? 0 }
    var duration: TimeInterval { player?.duration ?? 0 }

    /// 从头放一条；打不开（别的客户端用的格式系统不认识）就报错。
    func play(_ url: URL, messageID: String) throws {
        guard !Self.isInCall else { throw CancellationError() }
        stop()
        let player = try AVAudioPlayer(contentsOf: url)
        #if os(iOS)
        // .playback：静音开关拨着也出声，是用户自己点的。
        try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try AVAudioSession.sharedInstance().setActive(true)
        #endif
        let delegate = PlayerDelegate { [weak self] in self?.stop() }
        player.delegate = delegate
        guard player.play() else { throw CocoaError(.fileReadCorruptFile) }
        self.player = player
        self.delegate = delegate
        self.messageID = messageID
        isPlaying = true
    }

    func toggle() {
        if isPlaying { return pause() }
        guard let player, !Self.isInCall else { return }
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        isPlaying = player.play()
    }

    func pause() {
        guard isPlaying else { return }
        player?.pause()
        isPlaying = false
    }

    /// 跳到几成的地方（0…1）。
    func seek(to fraction: Double) {
        guard let player else { return }
        player.currentTime = min(max(0, fraction), 0.995) * player.duration
    }

    func stop() {
        guard let player else { return }
        player.stop()
        self.player = nil
        delegate = nil
        messageID = nil
        isPlaying = false
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }
}

private final class PlayerDelegate: NSObject, AVAudioPlayerDelegate {
    private let onFinish: @MainActor @Sendable () -> Void

    init(onFinish: @escaping @MainActor @Sendable () -> Void) { self.onFinish = onFinish }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let onFinish = onFinish
        Task { @MainActor in onFinish() }
    }
}
