import BeamCore
import SwiftUI

#if os(iOS)
/// 私聊右上角的电话：选语音还是视频。
struct CallMenu: View {
    let roomID: String

    var body: some View {
        Menu {
            Button("语音通话", systemImage: "phone") { CallCenter.shared.place(in: roomID, isVideo: false) }
            Button("视频通话", systemImage: "video") { CallCenter.shared.place(in: roomID, isVideo: true) }
        } label: {
            Label("通话", systemImage: "phone")
        }
        .accessibilityIdentifier("conversation-call")
    }
}
#endif

/// 聊天里的一条通话记录：图标、结果、时长。没接到的标红；iPhone 上点了回拨。
struct CallRecordBubble: View {
    let record: CallRecord
    let isOwn: Bool
    /// 回拨到哪个私聊；没有（群里不会有）就点不了。
    let roomID: String?
    let hasTail: Bool

    private var isMissed: Bool { record.isMissed(isOwn: isOwn) }

    private var icon: String {
        if record.isVideo { return isMissed ? "video.slash.fill" : "video.fill" }
        if isMissed { return "phone.down.fill" }
        return isOwn ? "phone.arrow.up.right.fill" : "phone.arrow.down.left.fill"
    }

    private var foreground: Color {
        if isMissed { return .beamDanger }
        return isOwn ? .white : .primary
    }

    var body: some View {
        #if os(iOS)
        if let roomID {
            Button { CallCenter.shared.place(in: roomID, isVideo: record.isVideo) } label: { label }
                .buttonStyle(.plain)
                .accessibilityHint("点按回拨")
        } else {
            label
        }
        #else
        label
        #endif
    }

    private var label: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .accessibilityHidden(true)
            Text(record.title(isOwn: isOwn))
            if let duration = record.duration {
                Text(CallRecord.clock(duration))
                    .monospacedDigit()
                    .foregroundStyle(isOwn ? Color.white.opacity(0.8) : Color.beamSecondary)
            }
        }
        .font(.body)
        .foregroundStyle(foreground)
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .background { BubbleBackground(isOwn: isOwn, hasTail: hasTail) }
        .contentShape(.rect)
    }
}
