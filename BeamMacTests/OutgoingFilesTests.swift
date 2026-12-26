import BeamCore
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Beam

/// 要发的文件认成什么：照片、视频，还是普通文件。
@Suite struct OutgoingFilesTests {
    private func file(_ name: String, _ data: Data) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "OutgoingFilesTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name)
        try data.write(to: url)
        return url
    }

    private func remove(_ url: URL) { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    /// 每包 `size` 字节，`offset` 处是同步字节。
    private func stream(packet size: Int, sync offset: Int) -> Data {
        var data = Data(count: size * 4)
        for packet in 0..<4 { data[packet * size + offset] = 0x47 }
        return data
    }

    /// 系统把 .ts 当视频，TypeScript 源码不能跟着当视频发。开头就是字母 G（0x47）的也不算。
    @Test(arguments: ["export const a = 1\n", "Generated\n" + String(repeating: "const a = 1\n", count: 40), ""])
    func typeScriptIsAPlainFile(source: String) async throws {
        #expect(OutgoingFiles.kind(of: UTType(filenameExtension: "ts")) == .video)
        for name in ["index.ts", "index.mts", "INDEX.TS"] {
            let url = try file(name, Data(source.utf8))
            defer { remove(url) }
            let described = await OutgoingFiles.describe(url)
            #expect(described.kind == .file, "\(name)")
            #expect(described.mimeType == "application/octet-stream", "\(name)")
            #expect(await LocationPrivacy.check(described) == .none, "\(name)")
        }
    }

    @Test func transportStreamIsStillAVideo() throws {
        let plain = try file("clip.ts", stream(packet: 188, sync: 0))
        let camera = try file("clip.mts", stream(packet: 192, sync: 4))
        defer { remove(plain); remove(camera) }
        #expect(OutgoingFiles.kind(of: OutgoingFiles.contentType(plain)) == .video)
        #expect(OutgoingFiles.kind(of: OutgoingFiles.contentType(camera)) == .video)
    }

    /// ImageIO 读不出 SVG，当照片发对方看到的是坏图。
    @Test func svgIsAPlainFile() async throws {
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10"/></svg>"#
        let url = try file("logo.svg", Data(svg.utf8))
        defer { remove(url) }
        let source = CGImageSourceCreateWithURL(url as CFURL, nil)
        #expect(source.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) } == nil)
        let described = await OutgoingFiles.describe(url)
        #expect(described.kind == .file)
        #expect(described.mimeType == "image/svg+xml")
        #expect(await LocationPrivacy.check(described) == .none)
    }

    @Test func pictureWithoutAnExtensionIsStillAPicture() throws {
        let data = NSMutableData()
        let context = try #require(CGContext(
            data: nil, width: 4, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        let url = try file("picture", data as Data)
        defer { remove(url) }
        #expect(OutgoingFiles.contentType(url) == .png)
    }
}
