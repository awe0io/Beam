import BeamCore
import Foundation
import Synchronization
import Testing
@testable import BeamMatrix

/// 不打开就一直等着的闸：装成 SDK 的慢速下载。和 SDK 一样不理会任务取消。
final class TestGate: Sendable {
    private let state = Mutex<(isOpen: Bool, waiting: [CheckedContinuation<Void, Never>])>((false, []))

    func wait() async {
        await withCheckedContinuation { continuation in
            let isOpen = state.withLock { state in
                if !state.isOpen { state.waiting.append(continuation) }
                return state.isOpen
            }
            if isOpen { continuation.resume() }
        }
    }

    func open() {
        let waiting = state.withLock { state in
            defer { state = (true, []) }
            return state.waiting
        }
        waiting.forEach { $0.resume() }
    }
}

/// SDK 下好的临时文件：没被挪走就随对象删掉。
private final class FakeFile: DownloadedFile {
    private let url: URL
    private let canMove: Bool

    init(in folder: String, contents: String = "原文件", canMove: Bool = true) throws {
        url = URL(filePath: folder).appending(path: UUID().uuidString)
        self.canMove = canMove
        // 退出登录后目录已经没了：SDK 手上的文件还开着，这里写不出来就算了。
        try? Data(contents.utf8).write(to: url)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func path() throws -> String { url.path(percentEncoded: false) }

    func persist(path: String) throws -> Bool {
        guard canMove else { return false }
        try FileManager.default.moveItem(atPath: try self.path(), toPath: path)
        return true
    }
}

/// 下载和取消、清缓存、退到后台、退出登录抢着来（#185、#190）。
@Suite struct AttachmentDownloaderTests {
    enum Interruption: CaseIterable {
        case cancel, clearCache, suspend, wipe
    }

    private let cache = FileManager.default.temporaryDirectory
        .appending(path: "BeamMatrixTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let files = AccountFiles()
    private let attachment = BeamCore.Attachment(kind: .file, filename: "合同.pdf", source: "mxc://beam.test/1")

    private var downloads: URL { cache.appending(path: "Downloads", directoryHint: .isDirectory) }
    private var downloader: AttachmentDownloader { AttachmentDownloader(cache: cache, files: files) }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    /// `Downloads` 里实际落了几个文件。
    private var savedFiles: [String] {
        let all = FileManager.default.enumerator(at: downloads, includingPropertiesForKeys: [.isRegularFileKey])
        return (all?.allObjects as? [URL] ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .map(\.lastPathComponent)
    }

    private func interrupt(_ interruption: Interruption, _ task: Task<URL, any Error>) {
        switch interruption {
        case .cancel: task.cancel()
        case .clearCache: files.clear(downloads)
        // 和 MatrixChatService.releaseClient、wipe 里的一样。
        case .suspend: files.gate.invalidate()
        case .wipe:
            files.gate.close()
            try? FileManager.default.removeItem(at: cache)
        }
    }

    /// 起一个下载，等它真的开始下了、停在半路。
    private func startSlowDownload(_ gate: TestGate, failing: Bool = false) async -> Task<URL, any Error> {
        let started = TestGate()
        let task = Task { [downloader, attachment] in
            try await downloader.download(attachment) { folder in
                started.open()
                await gate.wait()
                if failing { throw URLError(.networkConnectionLost) }
                return try FakeFile(in: folder)
            }
        }
        await started.wait()
        return task
    }

    @Test(arguments: [true, false])
    func savesTheFileAndReusesIt(canMove: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: cache) }
        let url = try await downloader.download(attachment) { try FakeFile(in: $0, canMove: canMove) }
        #expect(url.lastPathComponent == "合同.pdf")
        #expect(try String(contentsOf: url, encoding: .utf8) == "原文件")
        #expect(savedFiles == ["合同.pdf"])
        // 下过的直接用，不再下第二遍。
        let again = try await downloader.download(attachment) { _ in throw URLError(.badURL) }
        #expect(again == url)
    }

    @Test(arguments: Interruption.allCases)
    func interruptedDownloadLeavesNothing(_ interruption: Interruption) async throws {
        defer { try? FileManager.default.removeItem(at: cache) }
        let gate = TestGate()
        let task = await startSlowDownload(gate)
        interrupt(interruption, task)
        // SDK 没有取消口：之后才下完。
        gate.open()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(savedFiles.isEmpty)
        // 退出登录删掉的账号目录不能又建回来。
        if interruption == .wipe { #expect(!exists(cache)) }
    }

    /// 打断以后连接才断：不当成下载失败报给用户。
    @Test(arguments: Interruption.allCases)
    func failureAfterInterruptionIsSilent(_ interruption: Interruption) async throws {
        defer { try? FileManager.default.removeItem(at: cache) }
        let gate = TestGate()
        let task = await startSlowDownload(gate, failing: true)
        interrupt(interruption, task)
        gate.open()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func plainFailureIsReported() async throws {
        defer { try? FileManager.default.removeItem(at: cache) }
        await #expect(throws: ChatServiceError.self) {
            try await downloader.download(attachment) { _ in throw URLError(.networkConnectionLost) }
        }
        #expect(savedFiles.isEmpty)
    }

    /// 清完缓存、从后台回来以后重新点开，照常能下。
    @Test(arguments: [Interruption.clearCache, .suspend])
    func downloadsAgainAfterwards(_ interruption: Interruption) async throws {
        defer { try? FileManager.default.removeItem(at: cache) }
        let gate = TestGate()
        let old = await startSlowDownload(gate)
        interrupt(interruption, old)
        let url = try await downloader.download(attachment) { try FakeFile(in: $0, contents: "新的") }
        gate.open()
        await #expect(throws: CancellationError.self) { try await old.value }
        #expect(try String(contentsOf: url, encoding: .utf8) == "新的")
    }
}
