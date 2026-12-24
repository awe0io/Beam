import BeamCore
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Beam

extension AppTests {
    /// 会话页关了：下载停下、还没交出去的不再发、暂存的原文件删掉（#185、#186）。
    @Suite @MainActor struct ConversationLifecycle {
        private let route = ChatRoute.room(id: "!room:beam.example.com", name: "小林", isDirect: true)

        /// 会话页：模型 + 只有视图拿着的 `ConversationLifetime`。
        @MainActor private final class Page {
            let model = ConversationModel()
            private var lifetime: ConversationLifetime? = ConversationLifetime()
            private var running: Task<Void, Never>?

            init(_ route: ChatRoute, _ service: FakeChatService) {
                lifetime?.model = model
                running = Task { [model] in await model.run(route, chat: service) }
            }

            /// 页面没了：SwiftUI 取消 `.task`、放开 `@State`。模型这边故意还强引用着，和跑着的任务一样。
            func close() {
                running?.cancel()
                lifetime = nil
            }
        }

        private func open(_ service: FakeChatService) async -> Page {
            let page = Page(route, service)
            #expect(await eventually { page.model.phase == .ready })
            return page
        }

        // MARK: 要发的文件

        /// 每个测试自己的文件名，好在共用的暂存目录里认出来。
        private let prefix = UUID().uuidString.prefix(8)

        private func makeFile(_ name: String, _ contents: Data = Data("内容".utf8)) throws -> URL {
            let folder = FileManager.default.temporaryDirectory.appending(path: "Picked-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: "\(prefix)-\(name)")
            try contents.write(to: url)
            return url
        }

        /// 暂存目录里这个测试的文件还剩几个。
        private var staged: Int {
            let root = FileManager.default.temporaryDirectory.appending(path: "Outgoing", directoryHint: .isDirectory)
            let all = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects as? [URL]
            return (all ?? []).count(where: { $0.lastPathComponent.hasPrefix(prefix) })
        }

        private func photoWithLocation() throws -> Data {
            let context = try #require(CGContext(
                data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            let image = try #require(context.makeImage())
            let data = NSMutableData()
            let destination = try #require(CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil))
            let gps: [CFString: Any] = [
                kCGImagePropertyGPSLatitude: 35.68, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 139.76, kCGImagePropertyGPSLongitudeRef: "E",
            ]
            CGImageDestinationAddImage(destination, image, [kCGImagePropertyGPSDictionary: gps] as CFDictionary)
            #expect(CGImageDestinationFinalize(destination))
            return data as Data
        }

        // MARK: 发送（#186）

        /// 对照：页面开着，选的都按顺序发出去，暂存的删掉。
        @Test func sendsEverythingWhileOpen() async throws {
            let room = FakeRoom()
            let page = await open(FakeChatService(rooms: [room]))
            page.model.send(files: [try makeFile("1.txt"), try makeFile("2.txt")])
            #expect(await eventually { room.log.sent.count == 2 && staged == 0 })
            #expect(room.log.sent == ["\(prefix)-1.txt", "\(prefix)-2.txt"])
            #expect(page.model.error == nil)
            page.close()
        }

        private let replied = ChatMessage(
            id: "$replied", senderID: "@lin:beam.example.com", senderName: "小林", isOwn: false, kind: .text("看看这个"), date: .now)

        /// 回复时发文件：第一个带上回复的那条，后面的不带，回复条收起来。
        @Test func theFirstFileCarriesTheReply() async throws {
            let room = FakeRoom()
            let page = await open(FakeChatService(rooms: [room]))
            page.model.startReplying(to: replied)
            page.model.send(files: [try makeFile("1.txt"), try makeFile("2.txt")])
            #expect(page.model.replyingTo == nil)
            #expect(await eventually { room.log.sent.count == 2 })
            #expect(room.log.repliedTo == ["$replied", nil])
            #expect(page.model.replyingTo == nil)
            page.close()
        }

        /// 问位置时选了不发：回复条放回来。
        @Test func decliningToSendKeepsTheReply() async throws {
            let room = FakeRoom()
            let page = await open(FakeChatService(rooms: [room]))
            page.model.startReplying(to: replied)
            page.model.send(files: [try makeFile("1.jpg", try photoWithLocation())])
            #expect(await eventually { page.model.locationQuestion != nil })
            #expect(page.model.replyingTo == nil)
            page.model.answerLocation(removing: nil)
            #expect(page.model.replyingTo?.id == "$replied")
            #expect(room.log.sending.isEmpty)
            page.close()
        }

        @Test func closingWhilePreparingSendsNothing() async throws {
            let gate = TestGate()
            let room = FakeRoom(limitGate: gate)
            let page = await open(FakeChatService(rooms: [room]))
            let picked = try makeFile("1.txt")
            page.model.send(files: [picked])
            #expect(await eventually { room.log.limitAsked == 1 })
            page.close()
            gate.open()
            #expect(await eventually { page.model.preparingCount == 0 })
            await settle()
            #expect(room.log.sending.isEmpty)
            #expect(staged == 0)
            // 选择器给的临时副本也不留。
            #expect(!FileManager.default.fileExists(atPath: picked.path(percentEncoded: false)))
            #expect(page.model.error == nil)
        }

        /// 正问要不要去掉位置时关了页面：没人能答了，不问也不发。
        @Test func closingWhileAskingAboutLocationSendsNothing() async throws {
            let room = FakeRoom()
            let page = await open(FakeChatService(rooms: [room]))
            page.model.send(files: [try makeFile("1.jpg", try photoWithLocation())])
            #expect(await eventually { page.model.locationQuestion != nil })
            #expect(staged == 1)
            page.close()
            #expect(await eventually { page.model.locationQuestion == nil && staged == 0 })
            page.model.answerLocation(removing: false)
            await settle()
            #expect(room.log.sending.isEmpty)
        }

        /// 准备好了、在等聊天重新连上时关了页面。
        @Test func closingWhileWaitingToReconnectSendsNothing() async throws {
            let limit = TestGate(), reopen = TestGate()
            let old = FakeRoom(limitGate: limit), new = FakeRoom()
            let service = FakeChatService(rooms: [old, new], reopenGate: reopen)
            let page = await open(service)
            page.model.send(files: [try makeFile("1.txt")])
            #expect(await eventually { old.log.limitAsked == 1 })
            // 退到后台：消息流断了，重新打开卡住。
            old.endMessages()
            #expect(await eventually { service.opened == 2 })
            limit.open()
            #expect(await eventually { page.model.preparingCount == 0 && staged == 1 })
            page.close()
            reopen.open()
            #expect(await eventually { staged == 0 })
            await settle()
            #expect(old.log.sending.isEmpty)
            #expect(new.log.sending.isEmpty)
            #expect(page.model.error == nil)
        }

        /// 对照：页面还开着，重新连上以后接着发。
        @Test func reconnectingSendsWhatWasPrepared() async throws {
            let limit = TestGate(), reopen = TestGate()
            let old = FakeRoom(limitGate: limit), new = FakeRoom()
            let service = FakeChatService(rooms: [old, new], reopenGate: reopen)
            let page = await open(service)
            page.model.send(files: [try makeFile("1.txt")])
            #expect(await eventually { old.log.limitAsked == 1 })
            old.endMessages()
            #expect(await eventually { service.opened == 2 })
            limit.open()
            #expect(await eventually { page.model.preparingCount == 0 && staged == 1 })
            reopen.open()
            #expect(await eventually { new.log.sent.count == 1 })
            #expect(old.log.sending.isEmpty)
            page.close()
        }

        /// 一批发到一半关了页面：正在交的那一项停下，后面的不再交。
        @Test func closingMidBatchStopsTheRest() async throws {
            let gate = TestGate()
            let room = FakeRoom(sendGate: gate)
            let page = await open(FakeChatService(rooms: [room]))
            page.model.send(files: [try makeFile("1.txt"), try makeFile("2.txt"), try makeFile("3.txt")])
            #expect(await eventually { room.log.sending.count == 1 && page.model.queuedCount == 2 })
            page.close()
            gate.open()
            #expect(await eventually { page.model.queuedCount == 0 && staged == 0 })
            #expect(room.log.sending.count == 1)
            #expect(room.log.sent.isEmpty)
            #expect(page.model.error == nil)
        }

        /// 点“正在准备”的叉只取消还在准备的，不打断已经在发的。
        @Test func cancellingPreparationKeepsTheBatchBeingSent() async throws {
            let gate = TestGate()
            let room = FakeRoom(sendGate: gate)
            let page = await open(FakeChatService(rooms: [room]))
            page.model.send(files: [try makeFile("1.txt"), try makeFile("2.txt")])
            #expect(await eventually { room.log.sending.count == 1 })
            page.model.cancelPreparing()
            gate.open()
            #expect(await eventually { room.log.sent.count == 2 })
            page.close()
        }

        // MARK: 滚到哪里

        private func message(_ id: String, isOwn: Bool = false, replyTo: String? = nil) -> ChatMessage {
            var message = ChatMessage(
                id: id, senderID: isOwn ? "@me:x" : "@lin:x", senderName: "小林", isOwn: isOwn, kind: .text(id), date: .now,
                replyTo: replyTo.map { ChatMessage.Reply(senderName: "小林", preview: "原消息", eventID: $0) })
            message.eventID = "$" + id
            return message
        }

        /// 往上翻着的时候数新来的几条（自己发的不算），回到底部清零。
        @Test func countsNewMessagesWhileScrolledUp() async throws {
            let room = FakeRoom()
            let page = await open(FakeChatService(rooms: [room]))
            room.pushMessages([message("1")])
            #expect(await eventually { page.model.messages.count == 1 })
            page.model.setAtBottom(true)
            page.model.setAtBottom(false)
            room.pushMessages([message("1"), message("2"), message("3", isOwn: true), message("4")])
            #expect(await eventually { page.model.newBelow == 2 })
            page.model.setAtBottom(true)
            #expect(page.model.newBelow == 0)
            page.close()
        }

        /// 原消息已经载入：点引用直接请列表滚过去。
        @Test func jumpsToTheOriginal() async throws {
            let room = FakeRoom()
            let page = await open(FakeChatService(rooms: [room]))
            let reply = message("2", replyTo: "$1")
            room.pushMessages([message("1"), reply])
            #expect(await eventually { page.model.messages.count == 2 })
            page.model.jumpToOriginal(of: reply)
            #expect(await eventually { page.model.scrollRequest?.target == .message("1") })
            page.close()
        }

        /// 翻到头也没有：说一声，不一直翻。
        @Test func missingOriginalSaysSo() async throws {
            let room = FakeRoom(olderResult: true)
            let page = await open(FakeChatService(rooms: [room]))
            let reply = message("2", replyTo: "$gone")
            room.pushMessages([reply])
            #expect(await eventually { page.model.messages.count == 1 })
            page.model.jumpToOriginal(of: reply)
            #expect(await eventually { page.model.error != nil && page.model.findingOriginalOf == nil })
            #expect(page.model.scrollRequest == nil)
            page.close()
        }

        // MARK: 下载（#185）

        private let document = BeamCore.Attachment(kind: .file, filename: "合同.pdf", source: "document")

        @Test func closingThePageCancelsTheDownload() async throws {
            let gate = TestGate()
            let room = FakeRoom(downloadGate: gate)
            let page = await open(FakeChatService(rooms: [room]))
            page.model.open(document, messageID: "$1")
            #expect(await eventually { room.log.downloadsStarted == ["document"] })
            page.close()
            gate.open()
            #expect(await eventually { room.log.downloadsFinished["document"] == true })
            await settle()
            #expect(page.model.previewURL == nil)
            #expect(page.model.error == nil)
            // 关了以后不再开新的下载。
            page.model.open(document, messageID: "$2")
            await settle()
            #expect(room.log.downloadsStarted.count == 1)
        }

        /// 再点一下取消：马上回到没下载，晚到的结果不弹出来；之后还能重新下。
        @Test func tappingAgainCancelsAndLateResultIsIgnored() async throws {
            let gate = TestGate()
            let room = FakeRoom(downloadGate: gate)
            let page = await open(FakeChatService(rooms: [room]))
            page.model.open(document, messageID: "$1")
            #expect(await eventually { room.log.downloadsStarted.count == 1 })
            page.model.open(document, messageID: "$1")
            #expect(page.model.downloading.isEmpty)
            gate.open()
            #expect(await eventually { room.log.downloadsFinished["document"] == true })
            await settle()
            #expect(page.model.previewURL == nil)

            page.model.open(document, messageID: "$1")
            #expect(await eventually { page.model.previewURL != nil })
            #expect(page.model.downloading.isEmpty)
            page.close()
        }

        /// 实况照片的照片和视频一起下，一路失败：另一路收尾，报一次错，不打开。
        @Test(arguments: ["photo", "video"])
        func livePhotoWithOneHalfFailing(_ failing: String) async throws {
            let gate = TestGate()
            let room = FakeRoom(downloadGate: gate, failingSources: [failing])
            let page = await open(FakeChatService(rooms: [room]))
            let photo = BeamCore.Attachment(
                kind: .image, filename: "IMG_1.HEIC", source: "photo",
                livePhotoVideo: LivePhotoVideo(mimeType: "video/quicktime", size: 1, source: "video"))
            page.model.open(photo, messageID: "$1")
            #expect(await eventually { room.log.downloadsStarted.count == 2 })
            gate.open()
            #expect(await eventually { page.model.downloading.isEmpty })
            let other = failing == "photo" ? "video" : "photo"
            #expect(room.log.downloadsFinished.keys.sorted() == [other])
            #expect(page.model.livePhoto == nil)
            #expect(page.model.error == "下载失败：\(failing)")
            page.close()
        }

        // MARK: 往前翻

        /// 退到后台放开了 SDK、回来重新打开：要再触发一次翻页，不然顶上（“照片和文件”的底部）一直停在等待。
        @Test func reopeningTriggersPagingAgain() async throws {
            let first = FakeRoom(olderResult: false), second = FakeRoom(olderResult: true)
            let page = await open(FakeChatService(rooms: [first, second]))
            let pages = page.model.olderPages
            page.model.loadOlder(automatic: true)
            #expect(await eventually { page.model.olderPages == pages + 1 })
            #expect(!page.model.reachedStart)
            first.endMessages()
            // 页面靠 `olderPages` 变了再翻：重新打开这一下也要加一。
            #expect(await eventually { page.model.olderPages == pages + 2 })
            page.model.loadOlder(automatic: true)
            #expect(await eventually { page.model.reachedStart })
            #expect(second.log.olderLoads == 1)
            page.close()
        }

        /// 翻失败了停在“重试”：滚动触发的不再自己试，点了才试。
        @Test func failedPagingWaitsForTheUser() async throws {
            let room = FakeRoom(olderResult: nil)
            let page = await open(FakeChatService(rooms: [room]))
            page.model.loadOlder(automatic: true)
            #expect(await eventually { page.model.olderFailed })
            page.model.loadOlder(automatic: true)
            await settle()
            #expect(room.log.olderLoads == 1)
            page.model.loadOlder()
            #expect(await eventually { room.log.olderLoads == 2 })
            page.close()
        }

        // MARK: Mac 上换聊天

        /// 会话页没了、模型交给架子：和 `Page.close()` 一样，只是带着架子。
        private func leave(_ page: Page, to shelf: ConversationShelf) {
            page.model.setOnScreen(false)
            shelf.put(page.model, key: "a")
        }

        /// 切到别的聊天时文件还没交完：接着发完，发完自己关掉。
        @Test func theShelfFinishesSending() async throws {
            let gate = TestGate()
            let room = FakeRoom(sendGate: gate)
            let page = await open(FakeChatService(rooms: [room]))
            let shelf = ConversationShelf()
            page.model.send(files: [try makeFile("1.txt"), try makeFile("2.txt")])
            #expect(await eventually { room.log.sending.count == 1 })
            leave(page, to: shelf)
            #expect(shelf.model(for: "a") === page.model)
            gate.open()
            #expect(await eventually { room.log.sent.count == 2 && shelf.model(for: "a") == nil })
            page.close()
        }

        /// 下载也接着下，下好了不弹预览；中途回来还是原来那个模型。
        @Test func theShelfKeepsDownloading() async throws {
            let gate = TestGate()
            let room = FakeRoom(downloadGate: gate)
            let page = await open(FakeChatService(rooms: [room]))
            let shelf = ConversationShelf()
            page.model.open(BeamCore.Attachment(kind: .file, filename: "a.pdf", source: "a"), messageID: "$1")
            #expect(await eventually { !room.log.downloadsStarted.isEmpty })
            leave(page, to: shelf)
            gate.open()
            #expect(await eventually { page.model.downloading.isEmpty })
            #expect(room.log.downloadsFinished == ["a": false])
            #expect(page.model.previewURL == nil)
            page.close()
        }

        /// 没在忙的直接关掉；聊天删了，没做完的也不要了。
        @Test func theShelfLetsGo() async throws {
            let gate = TestGate()
            let room = FakeRoom(sendGate: gate)
            let page = await open(FakeChatService(rooms: [room]))
            let shelf = ConversationShelf()
            leave(page, to: shelf)
            #expect(shelf.model(for: "a") == nil)

            let busy = await open(FakeChatService(rooms: [room]))
            busy.model.send(files: [try makeFile("1.txt")])
            #expect(await eventually { room.log.sending.count == 1 })
            leave(busy, to: shelf)
            shelf.discard(key: "a")
            gate.open()
            await settle()
            #expect(room.log.sent.isEmpty)
            page.close()
            busy.close()
        }

        /// 键盘划过一个聊天、没停住：不算看过。停住了才标已读。
        @Test(arguments: [true, false])
        func passingByIsNotReading(_ leaves: Bool) async throws {
            let room = FakeRoom()
            let page = await open(FakeChatService(rooms: [room]))
            page.model.readDelay = .milliseconds(100)
            page.model.setAppLocked(false)
            page.model.setSceneActive(true)
            page.model.setOnScreen(true)
            page.model.setAtBottom(true)
            room.pushMessages([replied])
            #expect(await eventually { !page.model.messages.isEmpty })
            #expect(room.log.reads == 0)
            if leaves { page.model.setOnScreen(false) }
            try await Task.sleep(for: .milliseconds(300))
            #expect((room.log.reads > 0) == !leaves)
            page.close()
        }
    }
}
