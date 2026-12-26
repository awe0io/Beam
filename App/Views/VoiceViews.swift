import BeamCore
import SwiftUI

/// 正在录音时，输入框那一格换成它：删掉、录了多久、跟着声音动的波形、发送。
struct VoiceRecordingBar: View {
    let recorder: VoiceRecorder
    let canSend: Bool
    let onSend: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let barCount = 28

    var body: some View {
        let isReady = canSend && recorder.isLongEnough
        HStack(spacing: 8) {
            Button { recorder.discard() } label: {
                Image(systemName: "trash")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color.beamDanger)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("删掉录音")
            .accessibilityIdentifier("voice-discard")
            HStack(spacing: 6) {
                Circle()
                    .fill(recorder.phase == .recording ? Color.beamDanger : Color.secondary)
                    .frame(width: 8, height: 8)
                Text(VoiceNote.timeText(recorder.duration))
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(recorder.phase == .recording ? String(localized: "正在录音") : String(localized: "录好了"))
            .accessibilityValue(VoiceNote.timeText(recorder.duration))
            WaveformBars(levels: recent, playedFraction: 1, played: .primary, rest: .primary)
                .frame(height: 24)
                .frame(maxWidth: .infinity)
                .accessibilityHidden(true)
            Button(action: onSend) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(isReady ? Color.ownBubble : Color.secondary.opacity(0.25), in: Circle())
                    .frame(width: 38, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!isReady)
            .animation(Motion.snappy(reduceMotion), value: isReady)
            .accessibilityLabel("发送语音")
            .accessibilityIdentifier("voice-send")
        }
        .padding(.leading, 4)
        .padding(.trailing, 4)
        .frame(minHeight: 44)
        .sensoryFeedback(.impact, trigger: recorder.phase == .recording)
    }

    /// 最近的一小段，新的从右边进来；录好了画整段的。
    private var recent: [Float] {
        guard recorder.phase == .recording else { return VoiceNote.bars(recorder.levels, count: Self.barCount) }
        let tail = recorder.levels.suffix(Self.barCount)
        return Array(repeating: 0, count: Self.barCount - tail.count) + tail
    }
}

/// 一排竖条的波形，放过的和没放的两种颜色。
struct WaveformBars: View {
    let levels: [Float]
    let playedFraction: Double
    let played: Color
    let rest: Color

    var body: some View {
        Canvas { context, size in
            guard !levels.isEmpty else { return }
            let step = size.width / CGFloat(levels.count)
            let width = min(3, step * 0.55)
            for (index, level) in levels.enumerated() {
                let height = max(width, size.height * CGFloat(level))
                let rect = CGRect(x: CGFloat(index) * step + (step - width) / 2, y: (size.height - height) / 2, width: width, height: height)
                let isPlayed = (Double(index) + 0.5) / Double(levels.count) <= playedFraction
                context.fill(Path(roundedRect: rect, cornerRadius: width / 2), with: .color(isPlayed ? played : rest))
            }
        }
    }
}

/// 语音消息的气泡：播放键、波形、时长。放着的时候波形能点、能拖；没在放时点哪里都是播放。
struct VoiceBubble: View {
    let messageID: String
    let attachment: Attachment
    let isOwn: Bool
    let isSending: Bool
    let progress: Double?
    let isDownloading: Bool
    let downloadProgress: Double?
    let onTap: () -> Void

    /// 用 `@GestureState`：拖到一半列表滚起来、那条放完了，手势被系统取消，不会有 `onEnded`，得自己还原。
    @GestureState private var dragging: Double?

    private static let barCount = 32
    private static let barsWidth: CGFloat = 140

    private var player: VoicePlayer { .shared }
    private var isCurrent: Bool { player.messageID == messageID }
    private var tint: Color { isOwn ? .white : .accentColor }

    var body: some View {
        // 进度只在放着的时候一帧帧画，停着不动。
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !(isCurrent && player.isPlaying))) { _ in
            content(fraction: fraction)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(isOwn ? Color.ownBubble : Color.incomingBubble, in: .beamMedium)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "语音消息，\(VoiceNote.timeText(attachment.duration ?? 0))"))
        .accessibilityValue(accessibilityState)
        .accessibilityAddTraits([.isButton, .startsMediaSession])
        .accessibilityAction { onTap() }
    }

    private var fraction: Double {
        if let dragging { return dragging }
        guard isCurrent, player.duration > 0 else { return 0 }
        return player.currentTime / player.duration
    }

    private func content(fraction: Double) -> some View {
        HStack(spacing: 10) {
            Button(action: onTap) {
                ZStack {
                    Circle().fill(isOwn ? Color.white.opacity(0.2) : Color.primary.opacity(0.08))
                    if isSending || isDownloading {
                        TransferRing(value: isSending ? progress : downloadProgress, kind: isSending ? .upload : .download,
                                     color: tint, size: 34, showsPercent: false)
                    } else {
                        Image(systemName: isCurrent && player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(isOwn ? Color.white : Color.primary)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: 40, height: 40)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            WaveformBars(levels: VoiceNote.bars(attachment.waveform ?? [], count: Self.barCount), playedFraction: fraction,
                         played: tint, rest: isOwn ? Color.white.opacity(0.45) : Color.secondary.opacity(0.45))
                .frame(width: Self.barsWidth, height: 26)
                .contentShape(Rectangle())
                .onTapGesture { point in
                    if isCurrent { player.seek(to: point.x / Self.barsWidth) } else { onTap() }
                }
                .gesture(scrub, isEnabled: isCurrent)
            Text(VoiceNote.timeText(time(fraction: fraction)))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(isOwn ? Color.white.opacity(0.88) : .beamSecondary)
                .frame(minWidth: 34, alignment: .trailing)
        }
    }

    /// 放着时写放到哪，没放写一共多长。
    private func time(fraction: Double) -> TimeInterval {
        let total = attachment.duration ?? (isCurrent ? player.duration : 0)
        return isCurrent || dragging != nil ? total * fraction : total
    }

    private var scrub: some Gesture {
        DragGesture(minimumDistance: 6)
            .updating($dragging) { value, dragging, _ in dragging = min(1, max(0, value.location.x / Self.barsWidth)) }
            .onEnded { player.seek(to: $0.location.x / Self.barsWidth) }
    }

    private var accessibilityState: String {
        if isSending { return String(localized: "正在发送") }
        if isDownloading { return String(localized: "正在下载") }
        return isCurrent && player.isPlaying ? String(localized: "正在播放") : ""
    }
}
