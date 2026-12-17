import AVFoundation
import BeamCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 照片、视频里的拍摄位置（#20）：发给别人前提示可以去掉。“我的设备”里只有自己，照原样发。
///
/// 去掉位置时不重新编码：
/// - 照片：`CGImageDestinationCopyImageSource` 只改元数据，像素原样拷过去（JPEG、HEIC、PNG、TIFF 都行）。
/// - 视频：`AVAssetExportSession` 直通（passthrough）导出，`forSharing` 过滤掉位置这类隐私元数据，画面不重编码。
/// - 实况照片：配对的视频里也有位置，去掉位置时只发静态照片（再导出视频会破坏两份文件的配对）。
enum LocationPrivacy {
    struct Failure: UserFacingError {
        let filename: String
        var errorDescription: String? { String(localized: "“\(filename)”的位置信息去不掉，这一项没有发。") }
    }

    /// 查位置的结果。读不出元数据的算 `unknown`：问用户时当作可能带位置，选了“去掉位置”就一定走去除，
    /// 去不掉就不发（#64：以前读失败当成没有，会把带位置的原文件发出去）。
    enum Check: Equatable {
        case none, present, unknown

        /// 要不要问、选了“去掉”时要不要去。
        var mayHaveLocation: Bool { self != .none }
    }

    /// 这一项带不带拍摄位置（实况照片的视频也看）。
    static func check(_ file: OutgoingFile) async -> Check {
        switch file.kind {
        case .image:
            let photo = imageLocation(file.url)
            if photo == .present { return .present }
            guard let video = file.livePhotoVideo else { return photo }
            let paired = await videoLocation(video, mimeType: "video/quicktime")
            if paired == .present { return .present }
            return photo == .none && paired == .none ? .none : .unknown
        case .video:
            return await videoLocation(file.url, mimeType: file.mimeType)
        default:
            return .none
        }
    }

    /// 去掉位置后的新文件（放在新的暂存目录里，旧的由调用方照常 discard）。
    static func stripped(_ file: OutgoingFile) async throws -> OutgoingFile {
        let folder = try OutgoingFiles.stagingFolder()
        let destination = folder.appending(path: file.filename)
        // 没成功（包括去不掉、不用去）就把新建的暂存目录删掉，大视频不在磁盘上留到下次清理。
        var succeeded = false
        defer { if !succeeded { try? FileManager.default.removeItem(at: folder) } }
        switch file.kind {
        case .image:
            guard copyImageWithoutLocation(from: file.url, to: destination) else { throw Failure(filename: file.filename) }
        case .video:
            guard await exportVideoWithoutLocation(from: file.url, mimeType: file.mimeType, to: destination) else {
                throw Failure(filename: file.filename)
            }
        default:
            return file
        }
        var result = await OutgoingFiles.describe(destination)
        result.livePhotoVideo = nil
        succeeded = true
        return result
    }

    private static func imageLocation(_ url: URL) -> Check {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return .unknown }
        return properties[kCGImagePropertyGPSDictionary] != nil ? .present : .none
    }

    private static func videoLocation(_ url: URL, mimeType: String?) async -> Check {
        guard let items = try? await OutgoingFiles.asset(url, mimeType: mimeType).load(.metadata) else { return .unknown }
        let found = items.contains { item in
            item.identifier == .quickTimeMetadataLocationISO6709 || item.identifier == .commonIdentifierLocation
                || item.commonKey == .commonKeyLocation
        }
        return found ? .present : .none
    }

    private static func copyImageWithoutLocation(from source: URL, to destination: URL) -> Bool {
        guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil),
              let type = CGImageSourceGetType(imageSource),
              let imageDestination = CGImageDestinationCreateWithURL(destination as CFURL, type, 1, nil) else { return false }
        let options: [CFString: Any] = [kCGImageMetadataShouldExcludeGPS: true]
        var error: Unmanaged<CFError>?
        let copied = CGImageDestinationCopyImageSource(imageDestination, imageSource, options as CFDictionary, &error)
        // 失败时 ImageIO 交出来的错误对象归我们释放。
        _ = error?.takeRetainedValue()
        // 拷完再确认一次：确认不了或者没去掉都当失败，不能把带位置的发出去。
        return copied && imageLocation(destination) == .none
    }

    private static func exportVideoWithoutLocation(from source: URL, mimeType: String?, to destination: URL) async -> Bool {
        let asset = OutgoingFiles.asset(source, mimeType: mimeType)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else { return false }
        session.metadataItemFilter = .forSharing()
        let type: AVFileType = mimeType.flatMap { UTType(mimeType: $0) }?.conforms(to: .mpeg4Movie) == true ? .mp4 : .mov
        do {
            try await session.export(to: destination, as: type)
        } catch {
            return false
        }
        return await videoLocation(destination, mimeType: mimeType) == .none
    }
}
