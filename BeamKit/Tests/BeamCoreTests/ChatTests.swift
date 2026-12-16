import Foundation
import Testing
@testable import BeamCore

@Suite struct ListDiffTests {
    @Test func appliesEachKindInOrder() {
        var list = [1, 2, 3]
        list.apply([
            .pushFront(0),        // 0 1 2 3
            .pushBack(4),         // 0 1 2 3 4
            .insert(2, 9),        // 0 1 9 2 3 4
            .set(0, 7),           // 7 1 9 2 3 4
            .remove(1),           // 7 9 2 3 4
            .popFront,            // 9 2 3 4
            .popBack,             // 9 2 3
            .append([5, 6]),      // 9 2 3 5 6
            .truncate(3),         // 9 2 3
        ])
        #expect(list == [9, 2, 3])
    }

    @Test func resetAndClearReplaceEverything() {
        var list = [1, 2]
        list.apply(.reset([8]))
        #expect(list == [8])
        list.apply(.clear)
        #expect(list.isEmpty)
    }

    @Test func outOfRangeIsIgnored() {
        var list = [1]
        list.apply([.set(3, 0), .remove(5), .insert(4, 0), .truncate(10), .insert(-1, 0)])
        #expect(list == [1])
        var empty: [Int] = []
        empty.apply([.popFront, .popBack])
        #expect(empty.isEmpty)
    }

    @Test func insertAtEndAppends() {
        var list = [1]
        list.apply(.insert(1, 2))
        #expect(list == [1, 2])
    }
}

@Suite struct ChatMessagePreviewTests {
    @Test func textUsesFirstLine() {
        #expect(ChatMessage.preview(of: .text("晚上见\n带上电脑")) == "晚上见")
        #expect(ChatMessage.preview(of: .text("")) == "")
    }

    @Test func attachmentsAndUndecryptable() {
        #expect(ChatMessage.preview(of: .attachment(Attachment(kind: .image, filename: "IMG_0001.HEIC", source: "{}"))) == "[图片] IMG_0001.HEIC")
        #expect(ChatMessage.preview(of: .attachment(Attachment(kind: .file, filename: "合同.pdf", source: "{}"))) == "[文件] 合同.pdf")
        #expect(ChatMessage.preview(of: .undecryptable) == "无法解密的消息")
        #expect(ChatMessage.preview(of: .redacted) == "消息已撤回")
        #expect(ChatMessage.preview(of: .unsupported("贴纸")) == "[贴纸]")
    }
}

@Suite struct ContactInputTests {
    @Test(arguments: [
        ("lin", "@lin:beam.awe0.com"),
        ("  Lin ", "@lin:beam.awe0.com"),
        ("@lin", "@lin:beam.awe0.com"),
        ("@amy:example.com", "@amy:example.com"),
        ("amy:example.com", "@amy:example.com"),
    ])
    func parses(input: String, expected: String) {
        #expect(MatrixUserID.contact(fromInput: input, defaultServer: "beam.awe0.com")?.description == expected)
    }

    @Test(arguments: ["", "@", "林", "a b", "@amy:", "amy:exa mple.com"])
    func rejects(input: String) {
        #expect(MatrixUserID.contact(fromInput: input, defaultServer: "beam.awe0.com") == nil)
    }
}

@Suite struct AttachmentTests {
    @Test func aspectRatioIsClamped() {
        #expect(Attachment(kind: .image, filename: "a", width: 4000, height: 3000, source: "").aspectRatio == 0.75)
        #expect(Attachment(kind: .image, filename: "a", width: 100, height: 1000, source: "").aspectRatio == 3)
        #expect(Attachment(kind: .image, filename: "a", width: 1000, height: 100, source: "").aspectRatio == 1.0 / 3)
        #expect(Attachment(kind: .image, filename: "a", source: "").aspectRatio == 0.75)
        #expect(Attachment(kind: .image, filename: "a", width: 0, height: 10, source: "").aspectRatio == 0.75)
    }
}

@Suite struct LivePhotoTests {
    private func hex(_ string: String) -> Data {
        var data = Data()
        var index = string.startIndex
        while index < string.endIndex {
            let next = string.index(index, offsetBy: 2)
            data.append(UInt8(string[index..<next], radix: 16)!)
            index = next
        }
        return data
    }

    /// NIST SP 800-38A F.5.5（CTR-AES256）的前两块，第二块的计数器要从 …ff 进位。
    @Test func aesCTRMatchesNISTVector() throws {
        let key = hex("603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4")
        let iv = hex("f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff")
        let plaintext = hex("6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e51")
        let media = try EncryptedMedia.encrypt(plaintext, key: key, iv: iv)
        #expect(media.ciphertext == hex("601ec313775789a5b7a7f504bbf3d228f443e3ca4d62b59aca84e990cacaf5c5"))
        #expect(try EncryptedMedia.aesCTR(media.ciphertext, key: key, iv: iv) == plaintext)
    }

    @Test func randomKeyRoundTripsAndIVCounterStartsAtZero() throws {
        let plaintext = Data((0..<1000).map { UInt8($0 % 251) })
        let media = try EncryptedMedia.encrypt(plaintext)
        #expect(media.key.count == 32)
        #expect(media.iv.count == 16)
        #expect(media.iv.suffix(8) == Data(count: 8))
        #expect(media.ciphertext != plaintext)
        #expect(try EncryptedMedia.aesCTR(media.ciphertext, key: media.key, iv: media.iv) == plaintext)
    }

    @Test func extraContentRoundTripsThroughEventJSON() throws {
        let media = try EncryptedMedia.encrypt(Data(repeating: 7, count: 100))
        let extra = try LivePhotoContent.extraContentJSON(video: media, url: "mxc://beam.awe0.com/abc", mimeType: "video/quicktime")
        let content = try #require(JSONSerialization.jsonObject(with: Data(extra.utf8)) as? [String: Any])
        let event = try JSONSerialization.data(withJSONObject: ["type": "m.room.message", "content": content.merging(["msgtype": "m.image"]) { $1 }])
        let video = try #require(LivePhotoContent.video(inEventJSON: String(decoding: event, as: UTF8.self)))
        #expect(video.mimeType == "video/quicktime")
        #expect(video.size == 100)
        let source = try #require(JSONSerialization.jsonObject(with: Data(video.source.utf8)) as? [String: Any])
        let file = try #require(source["file"] as? [String: Any])
        #expect(file["url"] as? String == "mxc://beam.awe0.com/abc")
        #expect(file["v"] as? String == "v2")
        let key = try #require(file["key"] as? [String: Any])
        #expect(key["alg"] as? String == "A256CTR")
        #expect((key["k"] as? String)?.contains("=") == false)
        let attachment = Attachment(kind: .image, filename: "IMG_0001.HEIC", source: "{}", livePhotoVideo: video)
        #expect(attachment.livePhotoVideoAttachment?.filename == "IMG_0001.mov")
        #expect(attachment.livePhotoVideoAttachment?.kind == .video)
    }

    @Test func plainImageHasNoLivePhoto() {
        #expect(LivePhotoContent.video(inEventJSON: #"{"content":{"msgtype":"m.image","body":"a.jpg"}}"#) == nil)
        #expect(LivePhotoContent.video(inEventJSON: "not json") == nil)
    }
}

@Suite struct ServerConsoleTests {
    @Test func recognisesTuwunelAdminRoomOnOwnServer() {
        #expect(RoomSummary.isServerConsoleAlias("#admins:beam.awe0.com", userID: "@awe0:beam.awe0.com"))
        #expect(!RoomSummary.isServerConsoleAlias("#admins:matrix.org", userID: "@awe0:beam.awe0.com"))
        #expect(!RoomSummary.isServerConsoleAlias("#friends:beam.awe0.com", userID: "@awe0:beam.awe0.com"))
        #expect(!RoomSummary.isServerConsoleAlias(nil, userID: "@awe0:beam.awe0.com"))
        #expect(RoomSummary.serverConsoleAlias(userID: "@a:localhost:8448") == "#admins:localhost:8448")
        #expect(RoomSummary.serverConsoleAlias(userID: "nonsense") == nil)
    }
}

@Suite struct DirectContactTests {
    @Test func extractsJoinedDirectContactsInOrderAndDeduplicates() {
        let rooms = [
            RoomSummary(id: "!1:a", name: "小美", isDirect: true, membership: .joined, directUserID: "@amy:beam.awe0.com"),
            RoomSummary(id: "!2:a", name: "项目群", isDirect: false, membership: .joined, directUserID: "@bob:beam.awe0.com"),
            RoomSummary(id: "!3:a", name: "新邀请", isDirect: true, membership: .invited, directUserID: "@carol:beam.awe0.com"),
            RoomSummary(id: "!4:a", name: "小美旧聊", isDirect: true, membership: .joined, directUserID: "@amy:beam.awe0.com"),
            RoomSummary(id: "!5:a", name: "服务器管理", isDirect: true, membership: .joined, isServerConsole: true, directUserID: "@admin:beam.awe0.com"),
            RoomSummary(id: "!6:a", name: "   ", isDirect: true, membership: .joined, directUserID: "@bob:beam.awe0.com"),
            RoomSummary(id: "!7:a", name: "无效", isDirect: true, membership: .joined, directUserID: "invalid"),
        ]
        let contacts = DirectContact.from(rooms: rooms)
        #expect(contacts.map(\.id) == ["@amy:beam.awe0.com", "@bob:beam.awe0.com"])
        #expect(contacts.map(\.name) == ["小美", "bob"])
    }
}
