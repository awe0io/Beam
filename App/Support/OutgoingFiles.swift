import AVFoundation
import BeamCore
import CoreTransferable
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 从相册或“文件”选来的原文件：先拷进 App 自己的临时目录（相册给的文件只在回调里有效，
/// “文件”给的要安全作用域），再读出类型、大小、宽高、时长，交给 `ChatRoom.send(file:)`。
/// 不转码、不压缩：HEIC 还是 HEIC，ProRes 还是 ProRes。
enum OutgoingFiles {
    private static var outgoingRoot: URL {
        FileManager.default.temporaryDirectory.appending(path: "Outgoing", directoryHint: .isDirectory)
    }

    /// 每次发送一个新文件夹，文件名保持原样。
    static func stagingFolder() throws -> URL {
        let folder = outgoingRoot
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// 发完（SDK 已经把文件读进它自己的加密缓存）或发失败后，删掉这次拷的副本（照片和实况视频各一个文件夹）。
    static func discard(_ file: OutgoingFile) {
        for url in [file.url, file.livePhotoVideo].compactMap({ $0 }) {
            let folder = url.deletingLastPathComponent()
            // 只删我们自己建的 Outgoing/<UUID>/，别的地方一概不动。
            guard folder.deletingLastPathComponent().standardizedFileURL == outgoingRoot.standardizedFileURL else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// 启动时、退出登录时清掉所有发送副本和旧版本留在 Caches/Downloads 的下载（现在下载放在各账号目录里）。
    static func sweep() {
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: outgoingRoot)
        // 文件选择器（asCopy）拷进 tmp/<bundle>-Inbox 的副本也一起清（#66）。
        let temporary = fileManager.temporaryDirectory
        for folder in (try? fileManager.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil)) ?? []
        where folder.lastPathComponent.hasSuffix("-Inbox") {
            try? fileManager.removeItem(at: folder)
        }
        let legacyDownloads = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "Downloads", directoryHint: .isDirectory)
        try? fileManager.removeItem(at: legacyDownloads)
    }

    /// 从“文件”选来的（带安全作用域）拷一份再发。选择器已经拷进本 App 临时目录的副本（iOS 的 asCopy）
    /// 直接挪过来，不再拷第二份，也不留在 Inbox 里（#66）。
    static func stageImported(_ url: URL) throws -> URL {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let destination = try stagingFolder().appending(path: url.lastPathComponent)
        if isTemporaryCopy(url) {
            try FileManager.default.moveItem(at: url, to: destination)
        } else {
            try FileManager.default.copyItem(at: url, to: destination)
        }
        return destination
    }

    /// 是不是选择器拷到本 App 临时目录里的副本（不是用户“文件”里的原件）。
    static func isTemporaryCopy(_ url: URL) -> Bool {
        let temporary = FileManager.default.temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
        let root = temporary.hasSuffix("/") ? temporary : temporary + "/"
        return path.hasPrefix(root) && !path.hasPrefix(outgoingRoot.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false))
    }

    /// 不发了（超限、读不出来）：选择器给的临时副本删掉；用户“文件”里的原件不动。
    static func discardImported(_ url: URL) {
        guard isTemporaryCopy(url) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// “文件”里选来的文件有多大（拷之前先看，超过上限就不拷了）。
    static func size(ofImported url: URL) -> Int64? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
    }

    /// 读出要发的文件的信息。
    static func describe(_ url: URL) async -> OutgoingFile {
        let type = contentType(url)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        var file = OutgoingFile(
            url: url, kind: kind(of: type), filename: url.lastPathComponent,
            // 没扩展名、系统不认识的格式也照原样发：SDK 不收空的 MIME 类型。
            mimeType: type?.preferredMIMEType ?? "application/octet-stream", size: size)
        switch file.kind {
        case .image:
            if let size = imageSize(url) {
                file.width = size.width
                file.height = size.height
            }
        case .video:
            let asset = Self.asset(url, mimeType: file.mimeType)
            if let duration = try? await asset.load(.duration), duration.isNumeric {
                file.duration = duration.seconds
            }
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let loaded = try? await track.load(.naturalSize, .preferredTransform) {
                let rect = CGRect(origin: .zero, size: loaded.0).applying(loaded.1)
                file.width = Int(abs(rect.width).rounded())
                file.height = Int(abs(rect.height).rounded())
            }
        case .audio:
            if let duration = try? await asset(url, mimeType: file.mimeType).load(.duration), duration.isNumeric {
                file.duration = duration.seconds
            }
        case .file:
            break
        }
        return file
    }

    /// 是什么类型：先看扩展名；没扩展名或扩展名不认识的（“文件”里常见）看内容认，照片、视频照样读宽高、问位置（#64）。
    static func contentType(_ url: URL) -> UTType? {
        let named = url.pathExtension.isEmpty ? nil : UTType(filenameExtension: url.pathExtension)
        if named == nil || named?.isDynamic == true { return sniffedType(url) ?? named }
        return isSourceCode(url) ? .data : named
    }

    /// `.ts`、`.mts` 也是 TypeScript 源码的扩展名，系统一律当成 MPEG 传输流（视频）：看内容，不是视频的当普通文件发。
    /// 传输流一包 188 字节，每包开头是 0x47；`.mts` 每包前面多 4 字节时间戳。只看一包不够，0x47 就是字母 G。
    private static func isSourceCode(_ url: URL) -> Bool {
        guard ["ts", "mts"].contains(url.pathExtension.lowercased()),
              let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let bytes: [UInt8]
        // 空文件读出来是 nil，也不是视频；真读不了的按扩展名来。
        do { bytes = [UInt8](try handle.read(upToCount: 197) ?? Data()) } catch { return false }
        func isPacket(at first: Int, _ next: Int) -> Bool {
            bytes.count > next && bytes[first] == 0x47 && bytes[next] == 0x47
        }
        return !isPacket(at: 0, 188) && !isPacket(at: 4, 196)
    }

    /// 读视频：没扩展名时 AVFoundation 认不出格式，把认出来的类型告诉它。
    static func asset(_ url: URL, mimeType: String?) -> AVURLAsset {
        guard url.pathExtension.isEmpty || UTType(filenameExtension: url.pathExtension)?.isDynamic != false,
              let mimeType, mimeType != "application/octet-stream" else { return AVURLAsset(url: url) }
        return AVURLAsset(url: url, options: [AVURLAssetOverrideMIMETypeKey: mimeType])
    }

    /// 按内容认类型：ImageIO 认得的照片；文件头是 ISO 媒体（ftyp）的视频（QuickTime 或 MP4）。
    static func sniffedType(_ url: URL) -> UTType? {
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let identifier = CGImageSourceGetType(source) as String?,
           let type = UTType(identifier), type.conforms(to: .image) {
            return type
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 12), header.count == 12,
              header[4..<8] == Data("ftyp".utf8) else { return nil }
        return header[8..<12] == Data("qt  ".utf8) ? .quickTimeMovie : .mpeg4Movie
    }

    static func kind(of type: UTType?) -> ChatMessage.AttachmentKind {
        // SVG 是一段画图的代码，ImageIO 打不开：当照片发，对方看到的是一张坏图，还会问要不要去掉位置、又去不掉。
        guard let type, !type.conforms(to: .svg) else { return .file }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        return .file
    }

    /// 照片的宽高（按拍摄方向转过来的）。
    private static func imageSize(_ url: URL) -> (width: Int, height: Int)? {
        guard
            let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        // EXIF 方向 5–8 是转了 90°。
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? (height, width) : (width, height)
    }
}

/// 相册里选的一项，按原始格式拿文件（配合 PhotosPicker 的 `preferredItemEncoding: .current`）。
struct PickedOriginal: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .item) { received in
            let destination = try OutgoingFiles.stagingFolder().appending(path: received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: destination)
            return PickedOriginal(url: destination)
        }
    }
}
