#if os(iOS)
import AVKit
import BeamCore
import SwiftUI
@preconcurrency import WebRTC

/// 通话窗口里的内容：铺满的通话页，或者收起来的浮标。
struct CallRoot: View {
    let center: CallCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if center.isShown, let call = center.call {
                if center.isExpanded {
                    CallView(center: center, call: call)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
                } else {
                    CallBubble(center: center, call: call)
                        .transition(.opacity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(Motion.gentle(reduceMotion), value: center.isExpanded)
        .animation(Motion.gentle(reduceMotion), value: center.isShown)
    }
}

/// 通话页：对方的头像或画面、名字和时间，下面一排按钮。一直是深色的，不跟外观走（和系统的电话一样）。
private struct CallView: View {
    let center: CallCenter
    let call: Call

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.verticalSizeClass) private var height
    /// 看对方画面时点一下收起按钮，再点一下出来。
    @State private var hidesControls = false

    private var showsRemoteVideo: Bool { center.isRemoteCameraOn && center.remoteVideo != nil }
    private var canHideControls: Bool { showsRemoteVideo && !voiceOver && center.result == nil }
    private var controlsHidden: Bool { hidesControls && canHideControls }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if showsRemoteVideo, let track = center.remoteVideo {
                VideoTrackView(track: track)
                    .ignoresSafeArea()
                    .onTapGesture { withAnimation(Motion.standard(reduceMotion)) { hidesControls.toggle() } }
                    .accessibilityLabel("\(center.peerName) 的画面")
            }
            VStack(spacing: 0) {
                topBar
                if !showsRemoteVideo { identity }
                Spacer(minLength: 0)
                controls
                    .padding(.bottom, height == .compact ? 8 : 28)
            }
            .opacity(controlsHidden ? 0 : 1)
            .allowsHitTesting(!controlsHidden)
            if center.isCameraOn, let track = center.localVideo {
                ownPicture(track)
            }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        // 有画面看了，过几秒自己把按钮收起来。
        .task(id: AutoHide(canHide: canHideControls, hidden: hidesControls)) {
            guard canHideControls, !hidesControls else { return }
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            withAnimation(Motion.standard(reduceMotion)) { hidesControls = true }
        }
        .accessibilityAddTraits(.isModal)
    }

    private struct AutoHide: Equatable {
        let canHide: Bool
        let hidden: Bool
    }

    private var topBar: some View {
        ZStack {
            if showsRemoteVideo {
                VStack(spacing: 1) {
                    Text(center.peerName).font(.headline).lineLimit(1)
                    CallStatusText(center: center, call: call).font(.subheadline).opacity(0.85)
                }
                .shadow(color: .black.opacity(0.5), radius: 4)
                .padding(.horizontal, 60)
            }
            HStack {
                if center.result == nil, !center.showsAnswerButtons {
                    Button { center.isExpanded = false } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: Circle())
                    .accessibilityLabel("收起通话")
                }
                Spacer()
            }
        }
        .frame(minHeight: 44)
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    private var identity: some View {
        VStack(spacing: height == .compact ? 6 : 14) {
            if height != .compact {
                RoomAvatar(name: center.peerName, url: center.peer?.avatarURL, size: 120, colorSeed: call.roomID)
                    .padding(.top, 72)
                    .accessibilityHidden(true)
            }
            VStack(spacing: 6) {
                Text(center.peerName)
                    .font(.title.weight(.semibold))
                    .lineLimit(1)
                CallStatusText(center: center, call: call)
                    .font(.title3)
                    .opacity(0.7)
            }
            .padding(.horizontal, 24)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: 按钮

    @ViewBuilder private var controls: some View {
        if center.result != nil {
            EmptyView()
        } else if center.showsAnswerButtons {
            HStack(spacing: 96) {
                hangUpButton(label: String(localized: "拒接"))
                CallButton(systemImage: call.isVideo ? "video.fill" : "phone.fill", label: String(localized: "接听"), fill: .green) {
                    center.answer()
                }
            }
        } else {
            HStack(spacing: 18) {
                CallButton(systemImage: center.isCameraOn ? "video.fill" : "video.slash.fill",
                           label: center.isCameraOn ? String(localized: "关摄像头") : String(localized: "开摄像头"),
                           isOn: center.isCameraOn) { center.toggleCamera() }
                    .disabled(call.phase == .ringing)
                CallButton(systemImage: center.isMuted ? "mic.slash.fill" : "mic.fill",
                           label: center.isMuted ? String(localized: "取消静音") : String(localized: "静音"),
                           isOn: center.isMuted) { center.toggleMute() }
                speakerButton
                hangUpButton(label: String(localized: "挂断"))
            }
        }
    }

    private func hangUpButton(label: String) -> some View {
        CallButton(systemImage: "phone.down.fill", label: label, fill: .red) { center.hangUp() }
    }

    /// 连着耳机、车载时点了出系统的输出选择；没连就在听筒和扬声器之间换。
    @ViewBuilder private var speakerButton: some View {
        if center.hasExternalOutput {
            CallButton(systemImage: "headphones", label: String(localized: "声音从哪出")) {}
                .overlay { RoutePicker().frame(width: CallButton.size, height: CallButton.size) }
        } else {
            CallButton(systemImage: "speaker.wave.3.fill", label: String(localized: "扬声器"), isOn: center.isOnSpeaker) {
                center.toggleSpeaker()
            }
        }
    }

    /// 自己的小画面，点一下换前后摄像头。
    private func ownPicture(_ track: RTCVideoTrack) -> some View {
        Button { center.flipCamera() } label: {
            VideoTrackView(track: track)
                // 前置摄像头像照镜子一样左右翻（只是自己看到的）。
                .scaleEffect(x: center.isFrontCamera ? -1 : 1)
                .frame(width: height == .compact ? 132 : 104, height: height == .compact ? 88 : 148)
                .clipShape(.beamMedium)
                .overlay { RoundedRectangle.beamMedium.strokeBorder(.white.opacity(0.25), lineWidth: 0.5) }
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "arrow.triangle.2.circlepath.camera.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .padding(8)
                        .shadow(color: .black.opacity(0.6), radius: 3)
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("自己的画面，点按换前后摄像头")
        .padding(.top, 60)
        .padding(.trailing, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }
}

/// 通话页上的圆按钮。开着的是白底黑图标，关着的是玻璃；挂断红、接听绿。
private struct CallButton: View {
    static let size: CGFloat = 64

    let systemImage: String
    let label: String
    var isOn = false
    var fill: Color?
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 24, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(isOn ? .black : .white)
                .frame(width: Self.size, height: Self.size)
                .background { if let color = fill ?? (isOn ? .white : nil) { Circle().fill(color) } }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Circle())
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityLabel(label)
    }
}

/// “正在呼叫…”“3:05”“正在重连…”，打完了是结果。
private struct CallStatusText: View {
    let center: CallCenter
    let call: Call

    var body: some View {
        if let result = center.result {
            Text(result)
        } else if center.isReconnecting {
            Text("正在重连…")
        } else {
            switch call.phase {
            case .ringing:
                Text(call.isOutgoing ? String(localized: "正在呼叫…")
                    : CallRing.title(isVideo: call.isVideo))
            case .connecting: Text("正在连接…")
            case .connected(let since):
                TimelineView(.periodic(from: since, by: 1)) { context in
                    Text(CallRecord.clock(context.date.timeIntervalSince(since))).monospacedDigit()
                }
            }
        }
    }
}

/// 收起来的浮标：靠着屏幕一边，能拖；点了回到通话页。对方开着摄像头就是一小块画面。
private struct CallBubble: View {
    let center: CallCenter
    let call: Call

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("callBubbleOnLeft") private var isOnLeft = false
    /// 离顶上多高（占整个高度的几成）。
    @State private var position: CGFloat = 0.14
    @GestureState private var drag = CGSize.zero

    var body: some View {
        GeometryReader { geometry in
            content
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { center.bubbleFrame = $0 }
                .offset(drag)
                .padding(.top, geometry.size.height * position)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isOnLeft ? .topLeading : .topTrailing)
                .gesture(
                    DragGesture(minimumDistance: 6)
                        .updating($drag) { value, state, _ in state = value.translation }
                        .onEnded { value in
                            withAnimation(Motion.gentle(reduceMotion)) {
                                let start = isOnLeft ? 0 : geometry.size.width
                                isOnLeft = start + value.predictedEndTranslation.width < geometry.size.width / 2
                                let moved = position + value.translation.height / max(1, geometry.size.height)
                                position = min(max(0, moved), 0.75)
                            }
                        }
                )
        }
        .animation(Motion.snappy(reduceMotion), value: drag == .zero)
    }

    private var content: some View {
        Button { center.isExpanded = true } label: {
            Group {
                if center.isRemoteCameraOn, let track = center.remoteVideo {
                    VideoTrackView(track: track)
                        .frame(width: 96, height: 136)
                } else {
                    VStack(spacing: 4) {
                        Image(systemName: "phone.fill").font(.system(size: 20, weight: .medium))
                        CallStatusText(center: center, call: call)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .frame(width: 72, height: 72)
                    .background(Color.beamSuccess)
                    // 绿底白字在深色外观里不够清楚，固定用浅色的那档绿。
                    .environment(\.colorScheme, .light)
                }
            }
            .clipShape(.beamMedium)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
        .accessibilityLabel("返回通话")
        .accessibilityIdentifier("call-bubble")
    }
}

/// WebRTC 的画面。
private struct VideoTrackView: UIViewRepresentable {
    let track: RTCVideoTrack

    func makeUIView(context: Context) -> RTCMTLVideoView {
        let view = RTCMTLVideoView(frame: .zero)
        view.videoContentMode = .scaleAspectFill
        view.clipsToBounds = true
        return view
    }

    func updateUIView(_ view: RTCMTLVideoView, context: Context) {
        guard context.coordinator.track !== track else { return }
        context.coordinator.track?.remove(view)
        context.coordinator.track = track
        track.add(view)
    }

    static func dismantleUIView(_ view: RTCMTLVideoView, coordinator: Coordinator) {
        coordinator.track?.remove(view)
        coordinator.track = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor final class Coordinator {
        var track: RTCVideoTrack?
    }
}

/// 系统的声音输出选择（蓝牙耳机、听筒、扬声器），只借它的点按，图标自己画。
private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .clear
        view.activeTintColor = .clear
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
#endif
