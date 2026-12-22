import BeamCore
import CryptoKit
import Foundation
import MatrixRustSDK
import Synchronization

/// SDK 下好、解密好的一个临时文件；放开它文件就删掉。
protocol DownloadedFile: Sendable {
    func path() throws -> String
    /// 挪到 `path`。挪不了（不在同一个卷上）返回 false。
    func persist(path: String) throws -> Bool
}

extension MediaFileHandle: DownloadedFile {}

/// 把附件的原文件下到账号目录里。真正下载由 `fetch` 做（SDK 的 `getMediaFile`），这里管落盘：
/// 取消了、下载期间清了缓存 / 退到后台放开了 SDK / 退出登录了，结果都丢掉，不落盘（#185）。
struct AttachmentDownloader: Sendable {
    /// 这个账号自己的缓存目录。
    let cache: URL
    let files: AccountFiles

    /// 下到 <账号缓存目录>/Downloads/<来源的哈希>/<文件名>，下过的直接用；退出登录时随库删掉。
    /// SDK 解密时的临时文件也放在账号目录下（MediaTemp，作为参数交给 `fetch`），不落到系统的 tmp 里。
    func download(
        _ attachment: Attachment, fetch: (_ tempDir: String) async throws -> any DownloadedFile
    ) async throws -> URL {
        // 下载期间清了缓存、退到后台放开了 SDK：代次对不上，结果不落盘（#185）。
        let generation = files.gate.generation
        let temp = cache.appending(path: "MediaTemp", directoryHint: .isDirectory)
        let downloads = cache.appending(path: "Downloads", directoryHint: .isDirectory)
        let folder = downloads.appending(path: Self.digest(attachment.source), directoryHint: .isDirectory)
        let destination = folder.appending(path: Self.safeFilename(attachment.filename))
        if FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) {
            AttachmentCache.touch(folder)
            return destination
        }
        do {
            try files.gate.write(since: generation) { try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true) }
            let file = try await fetch(temp.path(percentEncoded: false))
            // SDK 的下载不跟着任务取消，会一直下完：取消了的到这里丢掉，不落盘（#185）。
            try Task.checkCancellation()
            // 下载期间退出登录了：账号目录已经删了，不再建回来、不落明文（临时文件随 file 释放删掉）。
            // 锁里只做建目录和改名（MediaTemp 和 Downloads 在同一个卷上，persist 是改名，很快）。
            // 同一个附件两处同时下（提前下载和点开撞上、转发的同一个文件）：先落盘的算数，后到的直接用它（#66）。
            let path = destination.path(percentEncoded: false)
            var persisted = false
            try files.gate.write(since: generation) {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: path) {
                    persisted = true
                } else {
                    persisted = try file.persist(path: path)
                }
            }
            if !persisted {
                // 改不了名（不在同一个卷上）才拷：拷大文件放在锁外，拷完再在锁里挪过去。目录被清掉时拷会失败，不会建回来。
                let partial = folder.appending(path: ".\(UUID().uuidString).part")
                defer { try? FileManager.default.removeItem(at: partial) }
                try FileManager.default.copyItem(atPath: try file.path(), toPath: partial.path(percentEncoded: false))
                try files.gate.write(since: generation) {
                    if !FileManager.default.fileExists(atPath: path) { try FileManager.default.moveItem(at: partial, to: destination) }
                }
            }
            // 运行期间也按上限清（以前只在启动时清，一直不关 App 会越攒越多，#66）。
            files.trimSoon(downloads, keeping: folder)
            return destination
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // 取消了、作废了以后才报的错（目录被清掉、连接断了）不算下载失败，界面不提示。
            if Task.isCancelled || !files.gate.isCurrent(generation) { throw CancellationError() }
            throw ChatServiceError.failed(localized("“\(attachment.filename)”没下载下来，请稍后再试"))
        }
    }

    private static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// 文件名里去掉路径分隔符，空的叫“文件”。
    private static func safeFilename(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        return cleaned.isEmpty || cleaned == "." || cleaned == ".." ? localized("文件") : cleaned
    }
}

/// 账号目录的写入闸（`FileGate`）和下载落盘后的后台清理。
final class AccountFiles: Sendable {
    let gate = FileGate()
    /// 后台清理正在跑（下载很多时不重复起）。
    private let trimming = Mutex(false)

    /// 下载落盘后在后台按上限清一次；刚下好的那个先摸一下（改成最近用过），不会被清掉。
    /// 一小时内打开过的也不删：预下载在后台完成时，用户可能正开着另一个大视频在看、在分享。
    func trimSoon(_ downloads: URL, keeping folder: URL) {
        AttachmentCache.touch(folder)
        let start = trimming.withLock { running -> Bool in
            guard !running else { return false }
            running = true
            return true
        }
        guard start else { return }
        Task.detached(priority: .background) { [self] in
            if gate.isOpen { AttachmentCache.trim(downloads, keeping: folder, sparingRecent: 3600) }
            trimming.withLock { $0 = false }
        }
    }

    /// 清掉下载过的附件，之前开始的下载作废。
    func clear(_ downloads: URL) {
        gate.invalidate { AttachmentCache.clear(downloads) }
    }
}
