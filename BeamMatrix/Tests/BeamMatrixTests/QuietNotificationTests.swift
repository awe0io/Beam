import BeamCore
import MatrixRustSDK
import Testing
@testable import BeamMatrix

/// 推送规则滤掉的事件在通知上写什么：认得出的写清楚，认不出的回 nil（照旧“新消息”，可能是真消息）。
struct QuietNotificationTests {
    private func preview(_ content: MessageLikeEventContent) -> String? {
        NotificationDecryptor.quietPreview { .messageLike(content: content) }
    }

    private func text(_ body: String) -> MessageLikeEventContent {
        .roomMessage(messageType: .text(content: TextMessageContent(body: body, formatted: nil)), inReplyToEventId: nil)
    }

    @Test func knownEventsAreNamed() {
        #expect(preview(.reactionContent(relatedEventId: "$a")) != nil)
        #expect(preview(.keyVerificationDone) != nil)
        #expect(preview(text("* 改过的字")) != nil)
    }

    @Test func realMessagesStayGeneric() {
        #expect(preview(text("晚上见")) == nil)
        #expect(preview(.sticker) == nil)
    }

    /// SDK 不认识取消回应，报错里带着类型（`{:?}` 打出来的）。
    @Test func reactionRemovalIsReadFromTheError() {
        func preview(_ message: String) -> String? {
            NotificationDecryptor.quietPreview { throw ClientError.Generic(msg: message, details: nil) }
        }
        #expect(preview("Unsupported Event Type: _Custom(\"io.awe0.beam.reaction.remove\")") != nil)
        #expect(preview("Unsupported Event Type: _Custom(\"com.example.other\")") == nil)
    }

    @Test func pollEventContents() throws {
        #expect(try PollEvents.response(to: "$poll", answers: ["a", "b"])
            == #"{"m.relates_to":{"event_id":"$poll","rel_type":"m.reference"},"org.matrix.msc3381.poll.response":{"answers":["a","b"]}}"#)
        let end = try PollEvents.end(of: "$poll")
        #expect(end.contains(#""org.matrix.msc3381.poll.end":{}"#))
        #expect(end.contains(#""event_id":"$poll""#))
    }

    /// 投票的回应、结束也只在报错里写类型：写枚举名还是协议里的名字都认。
    @Test func pollEventsAreReadFromTheError() {
        func load(_ type: String) throws -> TimelineEventContent {
            throw ClientError.Generic(msg: "Unsupported Event Type: \(type)", details: nil)
        }
        for type in ["UnstablePollResponse", "org.matrix.msc3381.poll.response"] {
            #expect(NotificationDecryptor.quietPreview { try load(type) } != nil)
            #expect(NotificationDecryptor.pollEndPreview { try load(type) } == nil)
        }
        for type in ["UnstablePollEnd", "org.matrix.msc3381.poll.end"] {
            #expect(NotificationDecryptor.quietPreview { try load(type) } != nil)
            #expect(NotificationDecryptor.pollEndPreview { try load(type) } != nil)
        }
    }

    /// 来电是自定义事件，同样从报错里认；不当成安静的通知。
    @Test func incomingCallIsReadFromTheError() {
        func load(_ type: String) throws -> TimelineEventContent {
            throw ClientError.Generic(msg: "Unsupported Event Type: _Custom(\"\(type)\")", details: nil)
        }
        #expect(NotificationDecryptor.callRing { try load("io.awe0.beam.call.ring.video") } == true)
        #expect(NotificationDecryptor.callRing { try load("io.awe0.beam.call.ring.voice") } == false)
        #expect(NotificationDecryptor.callRing { try load("com.example.other") } == nil)
        #expect(NotificationDecryptor.quietPreview { try load("io.awe0.beam.call.ring.voice") } == nil)
    }

    /// 明文来的、说不出是哪台设备发的信令一律不认。
    @Test func onlyEncryptedCallSignalsCount() throws {
        let info = EventEncryptionInfo(
            senderId: "@bob:x", senderDeviceId: "B1", senderCurve25519Key: nil, sessionId: nil,
            shieldState: .none, shieldStateStrict: .none)
        var message = ToDeviceMessage(
            eventType: "io.awe0.beam.call", senderId: "@mallory:x",
            content: #"{"version":1,"call_id":"c1","kind":"accept"}"#, encryptionInfo: info)
        #expect(CallSignalListener.received(message)?.from == CallPeer(userID: "@bob:x", deviceID: "B1"))
        message.encryptionInfo = nil
        #expect(CallSignalListener.received(message) == nil)
    }
}
