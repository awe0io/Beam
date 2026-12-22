import Foundation
import Synchronization
import Testing
@testable import BeamCore

/// 系统分享菜单的收件箱：扩展存、主程序取，中间可能退出登录、被杀。
@Suite struct ShareInboxTests {
    /// 可以半路换掉的登录记号。
    private final class Session: Sendable {
        private let value: Mutex<String?>
        init(_ value: String?) { self.value = Mutex(value) }
        var current: String? { value.withLock { $0 } }
        func set(_ new: String?) { value.withLock { $0 = new } }
    }

    private struct Fixture {
        let root: URL
        let session: Session
        let inbox: ShareInbox

        init(session: String? = "S1") throws {
            let base = FileManager.default.temporaryDirectory.appending(path: "share-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            root = base
            let holder = Session(session)
            self.session = holder
            inbox = ShareInbox(root: base.appending(path: "ShareInbox", directoryHint: .isDirectory)) { holder.current }
        }

        func source(_ name: String, _ content: String = "原文件") throws -> URL {
            let folder = root.appending(path: "src-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: name)
            try Data(content.utf8).write(to: url)
            return url
        }

        func isEmpty(_ session: String = "S1") -> Bool {
            let home = inbox.root.appending(path: session, directoryHint: .isDirectory)
            return ((try? FileManager.default.contentsOfDirectory(atPath: home.path(percentEncoded: false))) ?? []).isEmpty
        }

        func cleanUp() { try? FileManager.default.removeItem(at: root) }
    }

    @Test func savesAndClaimsOriginals() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let draft = try fixture.inbox.begin()
        // 重名的不互相盖。
        _ = try draft.add(copying: fixture.source("IMG_1.HEIC", "a"), index: 0)
        _ = try draft.add(copying: fixture.source("IMG_1.HEIC", "bb"), index: 1)
        // 没存完之前主程序看不见。
        #expect(fixture.inbox.pending().isEmpty)
        try fixture.inbox.publish(draft, text: " https://example.com \n", stillPhotos: 1)

        let share = try #require(fixture.inbox.pending().first)
        #expect(share.text == "https://example.com")
        #expect(share.stillPhotos == 1)
        #expect(share.files.map(\.lastPathComponent) == ["IMG_1.HEIC", "IMG_1.HEIC"])

        let claimed = try fixture.inbox.claim(share, into: fixture.root.appending(path: "out", directoryHint: .isDirectory))
        #expect(try claimed.map { String(decoding: try Data(contentsOf: $0), as: UTF8.self) } == ["a", "bb"])
        #expect(fixture.inbox.pending().isEmpty)
        #expect(fixture.isEmpty())
    }

    /// 取到一半不成：收件箱里还是完整的一份，能再取。
    @Test func failedClaimKeepsEverything() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let draft = try fixture.inbox.begin()
        _ = try draft.add(copying: fixture.source("a.txt", "a"), index: 0)
        _ = try draft.add(copying: fixture.source("b.txt", "b"), index: 1)
        try fixture.inbox.publish(draft, text: nil)
        let share = try #require(fixture.inbox.pending().first)
        // 第二个文件的位置被占着：建不了文件夹。
        let blocked = fixture.root.appending(path: "blocked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        try Data().write(to: blocked.appending(path: "1"))
        #expect(throws: (any Error).self) { _ = try fixture.inbox.claim(share, into: blocked) }
        #expect(fixture.inbox.pending() == [share])
        let claimed = try fixture.inbox.claim(share, into: fixture.root.appending(path: "out", directoryHint: .isDirectory))
        #expect(try claimed.map { String(decoding: try Data(contentsOf: $0), as: UTF8.self) } == ["a", "b"])
    }

    @Test func signedOutCannotSave() throws {
        let fixture = try Fixture(session: nil)
        defer { fixture.cleanUp() }
        #expect(throws: ShareInbox.Failure.signedOut) { _ = try fixture.inbox.begin() }
    }

    /// 存到一半退出登录（又登了别的账号）：不发布，也不留文件。
    @Test func signingOutHalfwayLeavesNothing() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let draft = try fixture.inbox.begin()
        _ = try draft.add(copying: fixture.source("a.txt"), index: 0)
        fixture.session.set("S2")
        #expect(throws: ShareInbox.Failure.signedOut) { try fixture.inbox.publish(draft, text: nil) }
        #expect(fixture.isEmpty("S1"))
        #expect(fixture.inbox.pending().isEmpty)
    }

    /// 上一个账号存好没发的，换了账号看不见、拿不走，清理时删掉。
    @Test func anotherAccountNeverSeesIt() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let draft = try fixture.inbox.begin()
        _ = try draft.add(copying: fixture.source("a.txt"), index: 0)
        try fixture.inbox.publish(draft, text: nil)
        let share = try #require(fixture.inbox.pending().first)
        fixture.session.set("S2")
        #expect(fixture.inbox.pending().isEmpty)
        #expect(throws: ShareInbox.Failure.signedOut) {
            _ = try fixture.inbox.claim(share, into: fixture.root.appending(path: "out", directoryHint: .isDirectory))
        }
        fixture.inbox.clean()
        #expect(fixture.isEmpty("S1"))
    }

    @Test func cleansAbandonedAndExpired() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let finished = try fixture.inbox.begin()
        _ = try finished.add(copying: fixture.source("a.txt"), index: 0)
        try fixture.inbox.publish(finished, text: nil)
        let abandoned = try fixture.inbox.begin()
        _ = try abandoned.add(copying: fixture.source("b.txt"), index: 0)

        // 刚存的、正在存的都不动。
        fixture.inbox.clean()
        #expect(fixture.inbox.pending().count == 1)
        #expect(FileManager.default.fileExists(atPath: abandoned.folder.path(percentEncoded: false)))
        // 两小时后：没存完的删，存好的留。
        fixture.inbox.clean(now: .now + 2 * 60 * 60)
        #expect(!FileManager.default.fileExists(atPath: abandoned.folder.path(percentEncoded: false)))
        #expect(fixture.inbox.pending().count == 1)
        // 过了一天：都不要了。
        #expect(fixture.inbox.pending(now: .now + 25 * 60 * 60).isEmpty)
        fixture.inbox.clean(now: .now + 25 * 60 * 60)
        #expect(fixture.isEmpty())
    }

    @Test func rejectsFoldersAndEmptyShares() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let draft = try fixture.inbox.begin()
        #expect(throws: ShareInbox.Failure.folder("src")) {
            let folder = fixture.root.appending(path: "src", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            _ = try draft.add(copying: folder, index: 0)
        }
        #expect(throws: ShareInbox.Failure.nothing) { try fixture.inbox.publish(draft, text: "  \n") }
        #expect(fixture.isEmpty())
    }
}
