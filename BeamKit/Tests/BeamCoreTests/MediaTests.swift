import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import BeamCore

@Suite struct MediaThumbnailTests {
    /// 2000×1000 的照片带 GPS：小图缩到 800×400、是 JPEG、不带位置。
    @Test func shrinksPhotosAndDropsMetadata() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "photo.jpg")
        let context = try #require(CGContext(
            data: nil, width: 2000, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 2000, height: 1000))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let gps: [CFString: Any] = [kCGImagePropertyGPSLatitude: 35.68, kCGImagePropertyGPSLongitude: 139.76]
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyGPSDictionary: gps] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        // 先确认原图里真有位置，不然下面“没带位置”什么也没测到（#64）。
        let original = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let originalProperties = try #require(CGImageSourceCopyPropertiesAtIndex(original, 0, nil) as? [CFString: Any])
        #expect(originalProperties[kCGImagePropertyGPSDictionary] != nil)

        let thumbnail = try #require(MediaThumbnail.image(at: url))
        #expect(thumbnail.width == 800)
        #expect(thumbnail.height == 400)
        #expect(thumbnail.data.prefix(2) == Data([0xFF, 0xD8]))
        let source = try #require(CGImageSourceCreateWithData(thumbnail.data as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyGPSDictionary] == nil)
    }

    @Test func noThumbnailForOtherFiles() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(await MediaThumbnail.make(for: OutgoingFile(url: url, kind: .file, filename: "a.txt")) == nil)
        #expect(MediaThumbnail.image(at: url) == nil)
    }
}

@Suite struct AttachmentCacheTests {
    private func makeEntry(_ root: URL, _ name: String, bytes: Int, daysAgo: Double) throws -> URL {
        let folder = root.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(count: bytes).write(to: folder.appending(path: "file.bin"))
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -daysAgo * 86_400)], ofItemAtPath: folder.path(percentEncoded: false))
        return folder
    }

    @Test func trimsTheLeastRecentlyUsedFirst() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let old = try makeEntry(root, "old", bytes: 300_000, daysAgo: 10)
        let middle = try makeEntry(root, "middle", bytes: 300_000, daysAgo: 5)
        let recent = try makeEntry(root, "recent", bytes: 300_000, daysAgo: 1)
        // 刚点开过 old：它变成最近用过的。
        AttachmentCache.touch(old)

        let before = AttachmentCache.size(of: root)
        #expect(before >= 900_000)
        let removed = AttachmentCache.trim(root, limit: before - 100_000)
        #expect(removed > 0)
        #expect(!FileManager.default.fileExists(atPath: middle.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: old.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: recent.path(percentEncoded: false)))
    }

    /// 刚下好、自己就超过上限的附件不删（不然交给界面的文件马上就没了）；别的照删。
    @Test func keepsTheFolderBeingOpened() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let other = try makeEntry(root, "other", bytes: 100_000, daysAgo: 3)
        let huge = try makeEntry(root, "huge", bytes: 500_000, daysAgo: 0)
        AttachmentCache.trim(root, limit: 200_000, keeping: huge)
        #expect(FileManager.default.fileExists(atPath: huge.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: other.path(percentEncoded: false)))
    }

    @Test func recentlyOpenedAttachmentsAreSpared() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let old = try makeEntry(root, "old", bytes: 100_000, daysAgo: 3)
        let watching = try makeEntry(root, "watching", bytes: 300_000, daysAgo: 0)
        let prefetched = try makeEntry(root, "prefetched", bytes: 300_000, daysAgo: 0)
        AttachmentCache.trim(root, limit: 200_000, keeping: prefetched, sparingRecent: 3600)
        // 正在看的（刚用过）不删，宁可暂时超过上限；久没用的照删。
        #expect(FileManager.default.fileExists(atPath: watching.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: prefetched.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: old.path(percentEncoded: false)))
    }

    @Test func underTheLimitNothingIsRemoved() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try makeEntry(root, "a", bytes: 1000, daysAgo: 1)
        #expect(AttachmentCache.trim(root, limit: 10_000_000) == 0)
        AttachmentCache.clear(root)
        #expect(AttachmentCache.size(of: root) == 0)
    }
}
