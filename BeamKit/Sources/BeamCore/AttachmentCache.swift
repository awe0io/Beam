import Foundation

/// 下载过的附件原文件：`<账号缓存目录>/Downloads/<来源的哈希>/<文件名>`，一个附件一个文件夹。
/// 只增不减会把空间撑爆：超过上限时从最久没用过的删起；“我”页可以一键清空。
/// 删了不影响聊天记录，再点开会重新下。
public enum AttachmentCache {
    /// 默认上限 2 GB（原画质视频几个就上 GB，太小了刚看过的又得重下）。
    public static let defaultLimit: Int64 = 2 * 1024 * 1024 * 1024

    /// 用过一次（点开已经下好的）：把文件夹的修改时间改成现在，清理时排在后面。
    public static func touch(_ folder: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: folder.path(percentEncoded: false))
    }

    /// 整个目录占了多少字节。
    public static func size(of root: URL) -> Int64 {
        entries(in: root).reduce(0) { $0 + $1.size }
    }

    /// 超过上限就从最久没用过的附件删起，删到上限以内。返回删掉的字节数。
    /// - Parameters:
    ///   - keeping: 不删的附件文件夹（刚下好、正要交给界面打开的那个，自己就超过上限时也不删）。
    ///   - sparingRecent: 这么多秒内用过的都不删：可能还开着在看、正在分享（预下载完成时触发的清理不能把正在看的视频删掉）。
    ///     宁可暂时超过上限，下次清理再删。
    @discardableResult
    public static func trim(_ root: URL, limit: Int64 = defaultLimit, keeping: URL? = nil,
                            sparingRecent: TimeInterval = 0, now: Date = Date()) -> Int64 {
        let kept = keeping?.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
        let recent = now.addingTimeInterval(-sparingRecent)
        var items = entries(in: root)
        var total = items.reduce(0) { $0 + $1.size }
        guard total > limit else { return 0 }
        items.sort { $0.date < $1.date }
        var removed: Int64 = 0
        for item in items where total > limit {
            if let kept, item.url.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false) == kept { continue }
            if sparingRecent > 0, item.date > recent { continue }
            guard (try? FileManager.default.removeItem(at: item.url)) != nil else { continue }
            total -= item.size
            removed += item.size
        }
        return removed
    }

    /// 全部删掉。
    public static func clear(_ root: URL) {
        try? FileManager.default.removeItem(at: root)
    }

    private struct Entry {
        let url: URL
        let size: Int64
        let date: Date
    }

    /// 每个附件文件夹的大小和最后用过的时间。
    private static func entries(in root: URL) -> [Entry] {
        let fileManager = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isDirectoryKey]
        guard let folders = try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: keys) else { return [] }
        return folders.map { folder in
            let date = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return Entry(url: folder, size: totalSize(folder), date: date)
        }
    }

    private static func totalSize(_ url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileSizeKey, .isRegularFileKey]
        if let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true {
            return Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }
}
