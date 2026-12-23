import Foundation

/// 系统分享菜单存进来、等主程序发出去的东西（docs/APPLE_SERVICES.md 第 2 项）。
///
/// 分享扩展只往里存，主程序只往外取，都在 App Group 的 `ShareInbox/<登录记号>/<uuid>/`：
/// - 没拷完的文件夹叫 `partial-<uuid>`，清单写好以后改名成 `<uuid>` 才算数，中途被杀了主程序看不见半份。
/// - 登录记号（`ShareSession`）退出登录时先清掉：扩展发布前后各核一次，对不上就删，不会串到下一个账号。
/// - 里面是明文原文件：锁屏时读不了（`.complete`），不进备份，发出、不发、退出登录就删，放一天没管也删。
public struct ShareInbox: Sendable {
    public static let maxItems = 20
    /// 和服务器的上传上限一样（主程序发之前还会按服务器实际的上限再看一次）。
    public static let maxFileSize: Int64 = 100 << 20
    public static let maxTotalSize: Int64 = 1 << 30
    static let lifetime: TimeInterval = 24 * 60 * 60
    /// 没拷完的留一小时：再久就是扩展被杀了。
    static let partialLifetime: TimeInterval = 60 * 60
    static let manifestName = "manifest.json"

    let root: URL
    let session: @Sendable () -> String?

    init(root: URL, session: @escaping @Sendable () -> String?) {
        self.root = root
        self.session = session
    }

    /// 没有 App Group（免签包、Mac）是 nil。
    public static let shared: ShareInbox? = SharedContainer.url.map { container in
        ShareInbox(root: container.appending(path: "ShareInbox", directoryHint: .isDirectory)) { ShareSession.current() }
    }

    public enum Failure: UserFacingError, Equatable {
        case signedOut
        case tooLarge(filename: String, size: Int64)
        case folder(String)
        case tooMuch
        case nothing

        public var errorDescription: String? {
            switch self {
            case .signedOut:
                localized("先打开 Beam 登录，再来分享。")
            case .tooLarge(let filename, let size):
                localized("“\(filename)”有 \(FileSize.string(bytes: size))，超过了 \(FileSize.string(bytes: ShareInbox.maxFileSize)) 的上限，发不了。")
            case .folder(let name):
                localized("“\(name)”是文件夹，先压缩成一个文件再分享。")
            case .tooMuch:
                localized("这些加起来太大了，分几次分享。")
            case .nothing:
                localized("这里面没有能发的东西。")
            }
        }
    }

    struct Manifest: Codable, Equatable {
        var created: Date
        /// 相对这个文件夹的路径：`0/IMG_0001.HEIC`。
        var files: [String]
        var text: String?
        /// 有几张实况照片只拿到了静态的那张。
        var stillPhotos: Int
    }

    /// 存好了、等着发的一份。
    public struct Share: Sendable, Equatable, Identifiable {
        public let id: String
        public let created: Date
        public let files: [URL]
        public let text: String?
        public let stillPhotos: Int
        let folder: URL
    }

    /// 正在存的一份（扩展用）。
    public struct Draft: Sendable {
        let id: String
        let session: String
        let folder: URL

        /// 拷一个文件进来，返回大小。每个文件单独一个小文件夹，重名也不打架，文件名保持原样。
        public func add(copying source: URL, index: Int) throws -> Int64 {
            let values = try source.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
            guard values.isDirectory != true else { throw Failure.folder(source.lastPathComponent) }
            let size = Int64(values.fileSize ?? 0)
            guard size <= ShareInbox.maxFileSize else {
                throw Failure.tooLarge(filename: source.lastPathComponent, size: size)
            }
            let slot = folder.appending(path: "\(index)", directoryHint: .isDirectory)
            try ShareInbox.makeFolder(slot)
            let destination = slot.appending(path: source.lastPathComponent)
            try FileManager.default.copyItem(at: source, to: destination)
            try ShareInbox.protect(destination)
            return size
        }

        public func discard() {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    // MARK: 扩展：存

    public func begin() throws -> Draft {
        guard let session = session() else { throw Failure.signedOut }
        let id = UUID().uuidString
        let folder = root.appending(path: session, directoryHint: .isDirectory)
            .appending(path: "partial-\(id)", directoryHint: .isDirectory)
        try Self.makeFolder(folder)
        var excluded = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? excluded.setResourceValues(values)
        return Draft(id: id, session: session, folder: folder)
    }

    /// 写清单、改名，主程序这才看得见。期间退出登录了就全删掉。
    public func publish(_ draft: Draft, text: String?, stillPhotos: Int = 0, now: Date = .now) throws {
        let files = try FileManager.default.contentsOfDirectory(at: draft.folder, includingPropertiesForKeys: nil)
            .compactMap { slot in Int(slot.lastPathComponent).map { ($0, slot) } }
            .sorted { $0.0 < $1.0 }
            .flatMap { index, slot in
                try FileManager.default.contentsOfDirectory(at: slot, includingPropertiesForKeys: nil)
                    .map { "\(index)/\($0.lastPathComponent)" }
            }
        let text = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !files.isEmpty || text?.isEmpty == false else {
            draft.discard()
            throw Failure.nothing
        }
        guard session() == draft.session else {
            draft.discard()
            throw Failure.signedOut
        }
        let manifest = Manifest(created: now, files: files, text: text?.isEmpty == false ? text : nil, stillPhotos: stillPhotos)
        let manifestURL = draft.folder.appending(path: Self.manifestName)
        try JSONEncoder().encode(manifest).write(to: manifestURL)
        try Self.protect(manifestURL)
        let published = draft.folder.deletingLastPathComponent().appending(path: draft.id, directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: draft.folder, to: published)
        // 改名的那一刻主程序可能正好退出登录、清完了收件箱：再核一次。
        guard session() == draft.session else {
            try? FileManager.default.removeItem(at: published)
            throw Failure.signedOut
        }
    }

    // MARK: 主程序：取

    /// 等着发的，先存的在前。只看这次登录的。
    public func pending(now: Date = .now) -> [Share] {
        guard let session = session() else { return [] }
        let home = root.appending(path: session, directoryHint: .isDirectory)
        let folders = (try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder -> Share? in
            guard UUID(uuidString: folder.lastPathComponent) != nil,
                  let data = try? Data(contentsOf: folder.appending(path: Self.manifestName)),
                  let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
                  now.timeIntervalSince(manifest.created) < Self.lifetime
            else { return nil }
            return Share(
                id: folder.lastPathComponent, created: manifest.created,
                files: manifest.files.map { folder.appending(path: $0) },
                text: manifest.text, stillPhotos: manifest.stillPhotos, folder: folder)
        }
        .sorted { $0.created < $1.created }
    }

    /// 选好发给谁了：文件挪到 `destination`（主程序自己的临时目录），收件箱里的那份删掉。
    /// 挪到一半不成（空间不够）就挪回去，收件箱里照旧是完整的一份，可以再试。
    /// 挪出来以后锁屏也能读：准备和上传的时候用户可能已经把手机锁了。
    public func claim(_ share: Share, into destination: URL) throws -> [URL] {
        guard let session = session(), share.folder.deletingLastPathComponent().lastPathComponent == session else {
            throw Failure.signedOut
        }
        var moved: [(from: URL, to: URL)] = []
        do {
            for (index, file) in share.files.enumerated() {
                let slot = destination.appending(path: "\(index)", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: slot, withIntermediateDirectories: true)
                let target = slot.appending(path: file.lastPathComponent)
                try FileManager.default.moveItem(at: file, to: target)
                moved.append((file, target))
            }
        } catch {
            for (from, to) in moved { try? FileManager.default.moveItem(at: to, to: from) }
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        remove(share)
        #if os(iOS)
        for (_, target) in moved {
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: target.path(percentEncoded: false))
        }
        #endif
        return moved.map(\.to)
    }

    public func remove(_ share: Share) {
        try? FileManager.default.removeItem(at: share.folder)
    }

    /// 启动、回到前台时清：别的登录留下的、没拷完被丢下的、放了一天没管的。
    public func clean(now: Date = .now) {
        let fileManager = FileManager.default
        let session = session()
        for home in (try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            guard home.lastPathComponent == session else {
                try? fileManager.removeItem(at: home)
                continue
            }
            let keys: Set<URLResourceKey> = [.contentModificationDateKey]
            for folder in (try? fileManager.contentsOfDirectory(at: home, includingPropertiesForKeys: Array(keys))) ?? [] {
                let modified = (try? folder.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
                let limit = folder.lastPathComponent.hasPrefix("partial-") ? Self.partialLifetime : Self.lifetime
                if now.timeIntervalSince(modified) >= limit { try? fileManager.removeItem(at: folder) }
            }
        }
    }

    /// 退出登录：全删（先清 `ShareSession`）。
    public func clear() {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: 文件保护

    private static func makeFolder(_ url: URL) throws {
        #if os(iOS)
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        #else
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        #endif
    }

    private static func protect(_ url: URL) throws {
        #if os(iOS)
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path(percentEncoded: false))
        #endif
    }
}

/// 这次登录的分享记号：分享扩展靠它知道登录了没有、存进哪一格。和推送的记号（`PushSession`）分开，互不牵连。
public enum ShareSession {
    static let key = "share.session"

    public static func current(_ defaults: UserDefaults = SharedContainer.defaults) -> String? {
        defaults.string(forKey: key)
    }

    /// 登录着就要有；没有就新建一个。
    public static func ensure(_ defaults: UserDefaults = SharedContainer.defaults) {
        if current(defaults) == nil { defaults.set(UUID().uuidString, forKey: key) }
    }

    public static func clear(_ defaults: UserDefaults = SharedContainer.defaults) {
        defaults.removeObject(forKey: key)
    }
}

/// 分享扩展界面上的字：扩展读不到主程序的翻译表，放在 BeamCore 的表里。
public enum ShareText {
    public static var preparing: String { localized("正在存进 Beam…") }
    public static var saved: String { localized("已经存好") }
    public static var savedHint: String { localized("打开 Beam，选发给谁。原样发出，不压缩。") }
    public static var failed: String { localized("没存进去") }
    public static var done: String { localized("完成") }
    public static var cancel: String { localized("取消") }
    public static var unreadable: String { localized("有一项没读出来，换个地方再分享一次。") }
    public static var notificationTitle: String { localized("选发给谁") }
    public static var notificationBody: String { localized("分享的内容已经存好，点这里继续发送") }
    /// 存好后提醒的那条通知；主程序打开选人页时收掉。
    public static let notificationID = "share-inbox" // l10n: 不翻

    /// “3 张照片、1 个视频、2 个文件”。
    public static func summary(photos: Int, videos: Int, files: Int, hasText: Bool) -> String {
        var parts: [String] = []
        if photos > 0 { parts.append(localized("\(photos) 张照片")) }
        if videos > 0 { parts.append(localized("\(videos) 个视频")) }
        if files > 0 { parts.append(localized("\(files) 个文件")) }
        if hasText { parts.append(localized("一段文字")) }
        return parts.joined(separator: localized("、"))
    }
}
