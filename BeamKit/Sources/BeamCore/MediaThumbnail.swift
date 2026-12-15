import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 照片、视频的预览小图：气泡里先显示它（几十 KB），点开才下原文件。
/// 原文件照样原样发（HEIC、ProRes 不动），这张只是给对方预览用的，跟着消息一起加密上传
/// （Matrix 标准的 `thumbnail_file`，别的客户端也认）。
public struct MediaThumbnail: Sendable, Equatable {
    public var data: Data
    public var width: Int
    public var height: Int
    public static let mimeType = "image/jpeg"

    /// 最长边的像素：气泡宽 240pt，3 倍屏 720 像素，再留一点。
    public static let maxPixelSize = 800
    static let quality = 0.75

    /// 按文件类型做一张；做不出来（格式不认识、视频没有画面）返回 nil，照样发、只是没有预览。
    public static func make(for file: OutgoingFile) async -> MediaThumbnail? {
        switch file.kind {
        case .image: image(at: file.url)
        case .video: await video(at: file.url)
        case .audio, .file: nil
        }
    }

    /// 照片：按拍摄方向转好，缩到最长边 800。HDR 照片出来是普通的 SDR 图。不带 EXIF（没有位置）。
    public static func image(at url: URL) -> MediaThumbnail? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return encode(image)
    }

    /// 视频：取开头一帧（避开一开始可能的黑帧，取 0.5 秒处，短视频取开头），转成 SDR。
    public static func video(at url: URL) async -> MediaThumbnail? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        generator.dynamicRangePolicy = .forceSDR
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity
        let duration = (try? await asset.load(.duration)).flatMap { $0.isNumeric ? $0.seconds : nil } ?? 0
        let time = CMTime(seconds: min(0.5, duration / 2), preferredTimescale: 600)
        guard let image = try? await generator.image(at: time).image else { return nil }
        return encode(image)
    }

    static func encode(_ image: CGImage) -> MediaThumbnail? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return MediaThumbnail(data: data as Data, width: image.width, height: image.height)
    }
}
