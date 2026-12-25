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

/// 两份列表应用同一串增量：换算后的始终等于把原始列表整份换算一遍，而且只换算新来的元素。
@Suite struct ListDiffMapTests {
    @Test func mappedListStaysInStepAndOnlyConvertsNewElements() {
        var raw: [Int] = []
        var mapped: [String?] = []
        var calls = 0
        func convert(_ value: Int) -> String? {
            calls += 1
            return value.isMultiple(of: 3) ? nil : "#\(value)"
        }
        let batches: [[ListDiff<Int>]] = [
            [.reset([1, 2, 3, 4])],
            [.pushBack(5), .pushFront(0)],
            [.set(2, 20), .insert(1, 7)],
            [.remove(0), .popBack, .append([8, 9])],
            [.truncate(3), .popFront],
            [.clear, .append([10, 11])],
        ]
        var expectedCalls = 0
        for batch in batches {
            raw.apply(batch)
            mapped.apply(batch.map { $0.map(convert) })
            expectedCalls += batch.reduce(0) { total, diff in
                switch diff {
                case .append(let values), .reset(let values): total + values.count
                case .pushFront, .pushBack, .insert, .set: total + 1
                default: total
                }
            }
            #expect(mapped == raw.map { $0.isMultiple(of: 3) ? nil : "#\($0)" })
            #expect(calls == expectedCalls)
        }
    }
}

@Suite struct ConnectionNoticeTests {
    @Test func subtitleOnlyWhenDisconnected() {
        #expect(ConnectionNotice.subtitle(networkAvailable: true, sync: .online) == nil)
        #expect(ConnectionNotice.subtitle(networkAvailable: true, sync: nil) == nil)
        #expect(ConnectionNotice.subtitle(networkAvailable: true, sync: .connecting) == nil)
        #expect(ConnectionNotice.subtitle(networkAvailable: true, sync: .offline, locale: .zhHans) == "没连上服务器，正在重试")
        // 手机没网优先：服务器那边还没来得及报断也先说没网。
        #expect(ConnectionNotice.subtitle(networkAvailable: false, sync: .online, locale: .zhHans) == "没有网络")
        #expect(ConnectionNotice.subtitle(networkAvailable: false, sync: .offline, locale: .zhHans) == "没有网络")
    }
}

/// 异步版和同步版结果一样，也只换算新来的元素（聊天列表的摘要要等 SDK）。
@Suite struct ListDiffAsyncMapTests {
    actor Counter {
        var calls = 0
        func convert(_ value: Int) -> String { calls += 1; return "#\(value)" }
    }

    @Test func asyncMapMatchesMapAndOnlyConvertsNewElements() async {
        let counter = Counter()
        let diffs: [ListDiff<Int>] = [.reset([1, 2]), .append([3, 4]), .set(0, 9), .insert(1, 5), .pushFront(0),
                                      .pushBack(6), .remove(2), .popFront, .popBack, .truncate(2), .clear]
        var viaAsync: [String] = []
        var viaSync: [String] = []
        for diff in diffs {
            viaAsync.apply(await diff.asyncMap { await counter.convert($0) })
            viaSync.apply(diff.map { "#\($0)" })
            #expect(viaAsync == viaSync)
        }
        #expect(await counter.calls == 8)
    }
}

/// 没起名字的会话（私聊、建群没填群名）：按里面的人拼名字。
@Suite struct UnnamedChatTests {
    @Test func listsEveryoneWhenThereAreFew() {
        #expect(UnnamedChat.title(names: ["小明"], others: 1, locale: .zhHans) == "小明")
        #expect(UnnamedChat.title(names: ["小明", "小红"], others: 2, locale: .zhHans) == "小明、小红")
        #expect(UnnamedChat.title(names: ["Amy", "Bob"], others: 2, locale: .english) == "Amy, Bob")
    }

    /// 写不下、名单还没拿全：写一共几个人，连自己也算上。
    @Test func countsEveryoneWhenNotAllAreShown() {
        #expect(UnnamedChat.title(names: ["甲", "乙", "丙", "丁", "戊"], others: 5, locale: .zhHans) == "甲、乙、丙、丁 等 6 人")
        #expect(UnnamedChat.title(names: ["小红"], others: 2, locale: .zhHans) == "小红 等 3 人")
        #expect(UnnamedChat.title(names: ["Amy"], others: 2, locale: .english) == "Amy and others (3 people)")
    }

    @Test func knowsNobody() {
        #expect(UnnamedChat.title(names: [], others: 2) == nil)
    }
}

@Suite struct ChatMessagePreviewTests {
    @Test func textCollapsesNewlines() {
        #expect(ChatMessage.preview(of: .text("晚上见\n带上电脑")) == "晚上见 带上电脑")
        #expect(ChatMessage.preview(of: .text("  第一行  \n\n  第二行 ")) == "第一行 第二行")
        #expect(ChatMessage.preview(of: .text("")) == "")
    }

    @Test func attachmentsAndUndecryptable() {
        #expect(ChatMessage.preview(of: .attachment(Attachment(kind: .image, filename: "IMG_0001.HEIC", source: "{}")), locale: .zhHans) == "[图片]")
        #expect(ChatMessage.preview(of: .attachment(Attachment(kind: .video, filename: "IMG_0002.MOV", source: "{}")), locale: .zhHans) == "[视频]")
        #expect(ChatMessage.preview(of: .attachment(Attachment(kind: .audio, filename: "voice.m4a", source: "{}")), locale: .zhHans) == "[语音]")
        #expect(ChatMessage.preview(of: .attachment(Attachment(kind: .file, filename: "合同.pdf", source: "{}")), locale: .zhHans) == "[文件] 合同.pdf")
        #expect(ChatMessage.preview(of: .attachment(Attachment(kind: .file, filename: "   ", source: "{}")), locale: .zhHans) == "[文件]")
        #expect(ChatMessage.preview(of: .undecryptable, locale: .zhHans) == "无法解密的消息")
        #expect(ChatMessage.preview(of: .redacted, locale: .zhHans) == "消息已撤回")
        #expect(ChatMessage.preview(of: .unsupported("Sticker", report: "贴纸")) == "[Sticker]")
        // 举报交给服务器的说明固定中文，不随界面语言变。
        let sticker = ChatMessage(id: "$1", senderID: "@a:x", senderName: "A", isOwn: false,
                                  kind: .unsupported("Sticker", report: "贴纸"), date: .now)
        #expect(sticker.reportContent == "[贴纸]")
        #expect(ChatMessage.preview(of: .attachment(Attachment(kind: .image, filename: "a.heic", source: "{}")), locale: .english) == "[Photo]")
        #expect(ChatMessage.preview(of: .attachment(Attachment(kind: .file, filename: "report.pdf", source: "{}")), locale: .english) == "[File] report.pdf")
    }

    /// 置顶的排前面，两组内部保持服务器给的顺序；手动标成未读也算有未读。
    @Test func pinnedFirstAndMarkedUnread() {
        let rooms = [
            RoomSummary(id: "!1", name: "A"),
            RoomSummary(id: "!2", name: "B", isPinned: true),
            RoomSummary(id: "!3", name: "C"),
            RoomSummary(id: "!4", name: "D", isPinned: true),
        ]
        #expect(RoomSummary.pinnedFirst(rooms).map(\.id) == ["!2", "!4", "!1", "!3"])
        #expect(!RoomSummary(id: "!1", name: "A").hasUnread)
        #expect(RoomSummary(id: "!1", name: "A", unreadCount: 2).hasUnread)
        #expect(RoomSummary(id: "!1", name: "A", isMarkedUnread: true).hasUnread)
    }

    /// 标已读：点的时候那条消息还是最后一条才清零；等服务器时来了新消息，未读数留着。
    @Test func markReadKeepsNewerUnread() {
        let swiped = Date(timeIntervalSince1970: 100)
        var room = RoomSummary(id: "!1", name: "A", lastActivity: swiped, unreadCount: 3, isMarkedUnread: true)
        room.markRead(upTo: swiped)
        #expect(!room.hasUnread)

        var newer = RoomSummary(id: "!1", name: "A", lastActivity: swiped.addingTimeInterval(1), unreadCount: 1, isMarkedUnread: true)
        newer.markRead(upTo: swiped)
        #expect(newer.unreadCount == 1)
        #expect(!newer.isMarkedUnread)
    }

    /// 别的客户端分享的位置：从 geo URI 读坐标（2026-12-18 录屏里原样显示成了 “Location was shared at geo:…”）。
    @Test func sharedLocation() throws {
        let location = try #require(SharedLocation(geoURI: "geo:30.7228122674785,111.3055133573;u=9.14682017077289"))
        #expect(location.latitude == 30.7228122674785)
        #expect(location.longitude == 111.3055133573)
        #expect(location.title == nil)
        #expect(location.coordinateText == "30.72281, 111.30551")
        #expect(location.mapsURL.absoluteString == "maps://?ll=30.722812,111.305513")
        // 带高度、带地点名（空白的名字当没有）。
        let named = try #require(SharedLocation(geoURI: " GEO:-33.8,151.2,40 ", title: "悉尼 A+B"))
        #expect(named.title == "悉尼 A+B")
        #expect(named.mapsURL.absoluteString.hasPrefix("maps://?ll=-33.800000,151.200000&q="))
        #expect(!named.mapsURL.absoluteString.contains("+"))
        #expect(SharedLocation(geoURI: "geo:1,2", title: "  ")?.title == nil)
        // 读不出坐标的不算位置。
        #expect(SharedLocation(geoURI: "https://maps.apple.com/?ll=1,2") == nil)
        #expect(SharedLocation(geoURI: "geo:91,0") == nil)
        #expect(SharedLocation(geoURI: "geo:abc,1") == nil)
        #expect(SharedLocation(geoURI: "geo:1") == nil)

        #expect(ChatMessage.preview(of: .location(location), locale: .zhHans) == "[位置]")
        #expect(ChatMessage.preview(of: .location(location), locale: .english) == "[Location]")
        let message = ChatMessage(id: "$1", senderID: "@a:x", senderName: "A", isOwn: false, kind: .location(location), date: .now)
        #expect(message.reportContent == "[位置] 30.72281, 111.30551")
    }
}

/// 照片、有小图的视频能直接显示；没小图的视频和别的文件不能（不拿原视频当图片下）。
@Suite struct AttachmentPreviewTests {
    @Test func whichAttachmentsShowAsImages() {
        #expect(Attachment(kind: .image, filename: "a.heic", source: "{}").hasImagePreview)
        #expect(Attachment(kind: .video, filename: "b.mov", source: "{}", thumbnailSource: "{}").hasImagePreview)
        #expect(!Attachment(kind: .video, filename: "c.mov", source: "{}").hasImagePreview)
        #expect(!Attachment(kind: .file, filename: "d.pdf", source: "{}", thumbnailSource: "{}").hasImagePreview)
        #expect(!Attachment(kind: .audio, filename: "e.m4a", source: "{}").hasImagePreview)
    }
}

@Suite struct ContactInputTests {
    @Test(arguments: [
        ("lin", ContactAddress.username("lin", server: "beam.awe0.com")),
        ("  Lin ", .username("lin", server: "beam.awe0.com")),
        ("@lin", .username("lin", server: "beam.awe0.com")),
        ("@amy:example.com", .account(MatrixUserID(localpart: "amy", server: "example.com"))),
        ("amy:example.com", .account(MatrixUserID(localpart: "amy", server: "example.com"))),
        // “我的二维码”分享出来的链接直接粘贴进来。
        (" https://beam.awe0.com/u/amy ", .username("amy", server: "beam.awe0.com")),
        // 没带 https:// 的、夹在一段话里的也认。
        ("Beam.awe0.com/u/amy", .username("amy", server: "beam.awe0.com")),
        ("加我 https://beam.awe0.com/u/amy，等你", .username("amy", server: "beam.awe0.com")),
        ("Add me (https://beam.awe0.com/u/amy).", .username("amy", server: "beam.awe0.com")),
        ("我是 https://matrix.to/#/@amy:example.com 。", .account(MatrixUserID(localpart: "amy", server: "example.com"))),
        ("https://matrix.to/#/@amy:example.com", .account(MatrixUserID(localpart: "amy", server: "example.com"))),
        ("matrix:u/amy:example.com", .account(MatrixUserID(localpart: "amy", server: "example.com"))),
    ])
    func parses(input: String, expected: ContactAddress) {
        #expect(MatrixUserID.contact(fromInput: input, defaultServer: "beam.awe0.com") == expected)
    }

    @Test(arguments: ["", "@", "林", "a b", "@amy:", "amy:exa mple.com",
                      "https://beam.awe0.com/", "https://example.com/u/amy",
                      "beam.awe0.com/u/", "看看 https://example.com/u/amy"])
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

    /// 分段加密写文件（实况视频不整个读进内存）：和一次加密的结果、哈希都一样，段边界不在 16 字节上也对。
    @Test func encryptFileMatchesInMemoryEncryption() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let plaintext = Data((0..<100_003).map { UInt8($0 % 251) })
        let input = folder.appending(path: "in.mov")
        let output = folder.appending(path: "out.bin")
        try plaintext.write(to: input)
        let key = Data((0..<32).map { UInt8($0) })
        var iv = Data((0..<8).map { UInt8(200 + $0) })
        iv.append(Data(count: 8))
        let keys = try EncryptedMedia.encryptFile(input, to: output, key: key, iv: iv, chunkSize: 1000 + 7)
        let whole = try EncryptedMedia.encrypt(plaintext, key: key, iv: iv)
        #expect(try Data(contentsOf: output) == whole.ciphertext)
        #expect(keys.size == Int64(plaintext.count))
        #expect(keys.sha256 == whole.keys.sha256)
        let random = try EncryptedMedia.encryptFile(input, to: output)
        #expect(try EncryptedMedia.aesCTR(try Data(contentsOf: output), key: random.key, iv: random.iv) == plaintext)
    }

    @Test func extraContentRoundTripsThroughEventJSON() throws {
        let media = try EncryptedMedia.encrypt(Data(repeating: 7, count: 100))
        let extra = try LivePhotoContent.extraContentJSON(video: media.keys, url: "mxc://beam.awe0.com/abc", mimeType: "video/quicktime")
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

@Suite struct ReadStatusTests {
    private func message(_ id: String, own: Bool, readBy: Set<String> = [], state: ChatMessage.SendState = .sent,
                         onServer: Bool = true) -> ChatMessage {
        var message = ChatMessage(id: id, senderID: own ? "@me:x" : "@a:x", senderName: own ? "我" : "A", isOwn: own,
                                  kind: .text("hi"), date: .now, sendState: state, isOnServer: onServer)
        message.readBy = readBy
        return message
    }

    @Test func noOwnMessage() {
        #expect(ChatMessage.readStatus(of: [message("1", own: false)]) == nil)
    }

    @Test func unreadIsSent() throws {
        let status = try #require(ChatMessage.readStatus(of: [message("1", own: false, readBy: ["@a:x"]), message("2", own: true)]))
        #expect(status.messageID == "2")
        #expect(status.readers == 0)
    }

    /// 对方读完又回了一条：他的回执挂在他自己那条上，也算读过自己那条。
    @Test func readersAfterOwnMessageCount() throws {
        let messages = [
            message("1", own: true, readBy: ["@b:x"]),
            message("2", own: false, readBy: ["@a:x"]),
        ]
        let status = try #require(ChatMessage.readStatus(of: messages))
        #expect(status.messageID == "1")
        #expect(status.readers == 2)
    }

    @Test func stillSendingShowsNothing() {
        #expect(ChatMessage.readStatus(of: [message("1", own: true, state: .sending(progress: nil), onServer: false)]) == nil)
    }
}

@Suite struct UserQRCodeTests {
    @Test(arguments: [
        ("https://beam.awe0.com/u/amy", ContactAddress.username("amy", server: "beam.awe0.com")),
        ("https://beam.awe0.com/u/Amy/", .username("amy", server: "beam.awe0.com")),
        ("https://beam.awe0.com/u/@amy?ref=qr", .username("amy", server: "beam.awe0.com")),
        ("https://BEAM.AWE0.COM/u/lin.2_a-b=c+d", .username("lin.2_a-b=c+d", server: "beam.awe0.com")),
        ("https://matrix.to/#/@amy:example.com", .account(MatrixUserID(localpart: "amy", server: "example.com"))),
        ("https://matrix.to/#/%40amy%3Aexample.com", .account(MatrixUserID(localpart: "amy", server: "example.com"))),
        ("https://matrix.to/#/@amy:example.com?via=example.com", .account(MatrixUserID(localpart: "amy", server: "example.com"))),
        ("matrix:u/amy:example.com", .account(MatrixUserID(localpart: "amy", server: "example.com"))),
        (" @Amy:example.com ", .account(MatrixUserID(localpart: "amy", server: "example.com"))),
    ])
    func parses(code: String, expected: ContactAddress) {
        #expect(MatrixUserID.fromQRCode(code) == expected)
    }

    @Test(arguments: ["https://matrix.to/#/!room:example.com", "https://example.com/#/@amy:example.com",
                      "http://beam.awe0.com/u/amy", "https://beam.awe0.com:8443/u/amy",
                      "https://beam.awe0.com/u/", "https://beam.awe0.com/u",
                      "https://beam.awe0.com/u/amy/extra", "https://beam.awe0.com/u/amy%2Fbob",
                      "https://beam.awe0.com/u/..", "https://beam.awe0.com/u/.",
                      "https://evil.example/u/amy",
                      "MATRIX-QR-LOGIN", "", "amy"])
    func rejects(code: String) {
        #expect(MatrixUserID.fromQRCode(code) == nil)
    }

    @Test func contactLinkMatchesServer() {
        let amy = MatrixUserID(localpart: "b1234567", server: "beam.awe0.com")
        #expect(amy.contactLink(username: "amy").absoluteString == "https://beam.awe0.com/u/amy")
        // 没有账户 ID 的写完整 ID：不能拿 Matrix ID 里那一段凑，那可能是别人的账户 ID。
        #expect(amy.contactLink(username: nil).absoluteString == "https://matrix.to/#/@b1234567:beam.awe0.com")
        #expect(amy.contactLink(username: "a/b").absoluteString == "https://matrix.to/#/@b1234567:beam.awe0.com")
        #expect(MatrixUserID(localpart: "amy", server: "example.com").contactLink(username: "amy").absoluteString
            == "https://matrix.to/#/@amy:example.com")
    }

    @Test func universalLinkParsing() throws {
        let valid = try #require(URL(string: "https://beam.awe0.com/u/Amy/?from=cam#top"))
        #expect(MatrixUserID.fromUniversalLink(valid) == .username("amy", server: "beam.awe0.com"))

        for bad in [
            "http://beam.awe0.com/u/amy",
            "https://beam.awe0.com/u/",
            "https://beam.awe0.com/u/amy/more",
            "https://matrix.to/#/@amy:beam.awe0.com",
            "https://beam.awe0.com/u/amy:other.com",
        ] {
            let url = try #require(URL(string: bad))
            #expect(MatrixUserID.fromUniversalLink(url) == nil)
        }
    }
}
