import Foundation

/// 录的语音消息：录多久、波形怎么算、时长怎么写（docs/RICH_MESSAGES.md“语音消息”）。
public enum VoiceNote {
    /// 太短的多半是误点，不发。
    public static let minDuration: TimeInterval = 1
    /// 到这么长自动停下，留着等人发或者删。
    public static let maxDuration: TimeInterval = 15 * 60
    /// 写进消息里的波形有几段（协议建议不超过 120）。
    public static let waveformSamples = 100

    /// 录音机报的音量（分贝，0 最响）换成 0…1；-50 分贝以下当作没声音。
    public static func level(decibels: Float) -> Float {
        guard decibels.isFinite else { return 0 }
        return min(1, max(0, (decibels + 50) / 50))
    }

    /// 并成 `count` 段，每段取最响的；不够就照原样，多不出来。
    public static func waveform(_ levels: [Float], count: Int = waveformSamples) -> [Float] {
        guard count > 0, levels.count > count else { return levels.map { min(1, max(0, $0)) } }
        return (0..<count).map { index in
            let start = index * levels.count / count
            let end = max(start + 1, (index + 1) * levels.count / count)
            return min(1, max(0, levels[start..<end].max() ?? 0))
        }
    }

    /// 画成正好 `count` 根：多了并起来，少了拉开。没有波形（别的客户端没带）画一排矮的。
    public static func bars(_ waveform: [Float], count: Int) -> [Float] {
        guard count > 0 else { return [] }
        guard !waveform.isEmpty else { return Array(repeating: 0, count: count) }
        if waveform.count > count { return Self.waveform(waveform, count: count) }
        return (0..<count).map { min(1, max(0, waveform[$0 * waveform.count / count])) }
    }

    /// “0:07”“12:30”“1:02:03”。
    public static func timeText(_ duration: TimeInterval) -> String {
        guard duration.isFinite, duration > 0 else { return "0:00" }
        let total = Int(min(duration, 359_999))
        let seconds = String(format: "%02d", total % 60)
        let minutes = total / 60 % 60
        guard total >= 3600 else { return "\(minutes):\(seconds)" }
        return "\(total / 3600):\(String(format: "%02d", minutes)):\(seconds)"
    }
}
