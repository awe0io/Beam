#if os(iOS)
import BeamCore
import Foundation
@preconcurrency import WebRTC

/// 包一层 WebRTC 的 `RTCPeerConnection`：进出都是值，不碰界面、不知道信令怎么走。
/// 不在主线程上隔离：WebRTC 在自己的线程上回调。标 `@unchecked Sendable`：它的对象本来就能从任意线程用（内部转到信令线程）。
final class PeerLink: NSObject, @unchecked Sendable {
    enum Event: Sendable {
        case candidate(CallSignal.IceCandidate)
        case connected
        /// 断了，可能自己会好。
        case disconnected
        case failed
    }

    /// 按发生的先后。
    let events: AsyncStream<Event>
    let audioTrack: RTCAudioTrack
    let videoTrack: RTCVideoTrack
    let videoSource: RTCVideoSource
    private let continuation: AsyncStream<Event>.Continuation
    private let factory: RTCPeerConnectionFactory
    private var connection: RTCPeerConnection!

    /// `relayOnly`：只走转发服务器，不把自己的地址给对方。
    init(relay: CallRelay?, relayOnly: Bool) throws {
        (events, continuation) = AsyncStream.makeStream()
        factory = RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(), decoderFactory: RTCDefaultVideoDecoderFactory())
        audioTrack = factory.audioTrack(with: factory.audioSource(with: nil), trackId: "audio")
        videoSource = factory.videoSource()
        videoTrack = factory.videoTrack(with: videoSource, trackId: "video")
        super.init()
        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        configuration.bundlePolicy = .maxBundle
        configuration.rtcpMuxPolicy = .require
        // 换了网络（Wi-Fi 换蜂窝）接着找新地址。
        configuration.continualGatheringPolicy = .gatherContinually
        configuration.iceTransportPolicy = relayOnly ? .relay : .all
        if let relay {
            configuration.iceServers = [RTCIceServer(urlStrings: relay.uris, username: relay.username, credential: relay.password)]
        }
        guard let connection = factory.peerConnection(with: configuration, constraints: Self.constraints, delegate: self) else {
            throw CocoaError(.featureUnsupported)
        }
        self.connection = connection
    }

    private static var constraints: RTCMediaConstraints {
        RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
    }

    /// 对方的画面。协商好以后才有。
    var remoteVideoTrack: RTCVideoTrack? {
        connection.transceivers.first { $0.mediaType == .video }?.receiver.track as? RTCVideoTrack
    }

    /// 主叫先开口。声音和画面两路一开始就都谈好，以后开关摄像头不用重新协商。
    func offer(restarting: Bool = false) async throws -> String {
        if connection.transceivers.isEmpty {
            let direction = RTCRtpTransceiverInit()
            direction.direction = .sendRecv
            _ = connection.addTransceiver(with: audioTrack, init: direction)
            _ = connection.addTransceiver(with: videoTrack, init: direction)
        }
        if restarting { connection.restartIce() }
        let sdp = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, any Error>) in
            connection.offer(for: Self.constraints, completionHandler: Self.finish(continuation))
        }
        try await set(local: .offer, sdp)
        return sdp
    }

    func answer(to offer: String) async throws -> String {
        try await set(remote: .offer, offer)
        for transceiver in connection.transceivers {
            transceiver.setDirection(.sendRecv, error: nil)
            if transceiver.sender.track == nil {
                transceiver.sender.track = transceiver.mediaType == .video ? videoTrack : audioTrack
            }
        }
        let sdp = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, any Error>) in
            connection.answer(for: Self.constraints, completionHandler: Self.finish(continuation))
        }
        try await set(local: .answer, sdp)
        return sdp
    }

    func accept(answer: String) async throws {
        try await set(remote: .answer, answer)
    }

    var hasRemoteDescription: Bool { connection.remoteDescription != nil }

    /// 有一个加不上（格式不认识、网络那头已经没了）不要紧，还有别的。
    func add(_ candidates: [CallSignal.IceCandidate]) {
        for candidate in candidates {
            connection.add(RTCIceCandidate(sdp: candidate.sdp, sdpMLineIndex: candidate.line, sdpMid: candidate.mid)) { _ in }
        }
    }

    func close() {
        connection.close()
        continuation.finish()
    }

    private static func finish(
        _ continuation: CheckedContinuation<String, any Error>
    ) -> @Sendable (RTCSessionDescription?, (any Error)?) -> Void {
        { description, error in
            if let description {
                continuation.resume(returning: description.sdp)
            } else {
                continuation.resume(throwing: error ?? CocoaError(.featureUnsupported))
            }
        }
    }

    private static func finish(_ continuation: CheckedContinuation<Void, any Error>) -> @Sendable ((any Error)?) -> Void {
        { error in
            if let error { continuation.resume(throwing: error) } else { continuation.resume() }
        }
    }

    private func set(local type: RTCSdpType, _ sdp: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.setLocalDescription(RTCSessionDescription(type: type, sdp: sdp), completionHandler: Self.finish(continuation))
        }
    }

    private func set(remote type: RTCSdpType, _ sdp: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.setRemoteDescription(RTCSessionDescription(type: type, sdp: sdp), completionHandler: Self.finish(continuation))
        }
    }
}

extension PeerLink: RTCPeerConnectionDelegate {
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        continuation.yield(.candidate(CallSignal.IceCandidate(sdp: candidate.sdp, mid: candidate.sdpMid, line: candidate.sdpMLineIndex)))
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        switch newState {
        case .connected: continuation.yield(.connected)
        case .disconnected: continuation.yield(.disconnected)
        case .failed: continuation.yield(.failed)
        default: break
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
}
#endif
