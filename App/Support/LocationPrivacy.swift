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
        var errorDescription: String? { "“\(filename)”的位置信息去不掉，这一项没有发。" }
    }

    /// 这一项带不带拍摄位置（实况照片的视频也看）。
    static func hasLocation(_ file: OutgoingFile) async -> Bool {
        switch file.kind {
        case .image:
            if imageHasLocation(file.url) { return true }
            if let video = file.livePhotoVideo { return await videoHasLocation(video) }
            return false
        case .video:
            return await videoHasLocation(file.url)
        default:
            return false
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
            guard await exportVideoWithoutLocation(from: file.url, to: destination) else { throw Failure(filename: file.filename) }
        default:
            return file
        }
        var result = await OutgoingFiles.describe(destination)
        result.livePhotoVideo = nil
        succeeded = true
        return result
    }

    private static func imageHasLocation(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return false }
        return properties[kCGImagePropertyGPSDictionary] != nil
    }

    private static func videoHasLocation(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.metadata) else { return false }
        return items.contains { item in
            item.identifier == .quickTimeMetadataLocationISO6709 || item.identifier == .commonIdentifierLocation
                || item.commonKey == .commonKeyLocation
        }
    }

    private static func copyImageWithoutLocation(from source: URL, to destination: URL) -> Bool {
        guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil),
              let type = CGImageSourceGetType(imageSource),
              let imageDestination = CGImageDestinationCreateWithURL(destination as CFURL, type, 1, nil) else { return false }
        let options: [CFString: Any] = [kCGImageMetadataShouldExcludeGPS: true]
        var error: Unmanaged<CFError>?
        let copied = CGImageDestinationCopyImageSource(imageDestination, imageSource, options as CFDictionary, &error)
        // 拷完再确认一次：没去掉就当失败，不能把带位置的发出去。
        return copied && !imageHasLocation(destination)
    }

    private static func exportVideoWithoutLocation(from source: URL, to destination: URL) async -> Bool {
        let asset = AVURLAsset(url: source)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else { return false }
        session.metadataItemFilter = .forSharing()
        let type: AVFileType = UTType(filenameExtension: source.pathExtension)?.conforms(to: .mpeg4Movie) == true ? .mp4 : .mov
        do {
            try await session.export(to: destination, as: type)
        } catch {
            return false
        }
        return await !videoHasLocation(destination)
    }
}
