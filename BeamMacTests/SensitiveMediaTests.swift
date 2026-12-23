import BeamCore
import CoreGraphics
import Foundation
import Testing
@testable import Beam

private final class StubSensitiveBackend: SensitiveContentBackend, @unchecked Sendable {
    var enabled: Bool
    var imageResult: Result<Bool, any Error> = .success(false)
    var imageFileResult: Result<Bool, any Error> = .success(false)
    var videoFileResult: Result<Bool, any Error> = .success(false)
    private(set) var imageCalls = 0
    private(set) var imageFileCalls = 0
    private(set) var videoFileCalls = 0

    init(enabled: Bool = true) {
        self.enabled = enabled
    }

    var isEnabled: Bool { enabled }

    func analyze(image: CGImage) async throws -> Bool {
        imageCalls += 1
        return try imageResult.get()
    }

    func analyze(imageFile: URL) async throws -> Bool {
        imageFileCalls += 1
        return try imageFileResult.get()
    }

    func analyze(videoFile: URL) async throws -> Bool {
        videoFileCalls += 1
        return try videoFileResult.get()
    }
}

private enum StubAnalysisError: Error { case unavailable }

private func tinyImage() throws -> CGImage {
    let context = try #require(CGContext(
        data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    return try #require(context.makeImage())
}

@MainActor
@Suite struct SensitiveMediaTests {
    @Test func disabledPolicySkipsAnalysisAndNeverCovers() async throws {
        let backend = StubSensitiveBackend(enabled: false)
        backend.imageResult = .success(true)
        let media = SensitiveMedia(backend: backend)

        #expect(!media.shouldCheck(kind: .image, isOwn: false))
        #expect(!media.isCovered(source: "mxc://a/1", kind: .image, isOwn: false))

        let verdict = await media.checkThumbnail(try tinyImage(), for: "mxc://a/1")
        #expect(verdict == .safe)
        #expect(backend.imageCalls == 0)
        // 关闭期间不缓存 .safe：用户后来在系统设置里开启，应该真正检查。
        #expect(media.effectiveVerdict(for: "mxc://a/1") == nil)
    }

    @Test func ownAndNonVisualAttachmentsAreNeverChecked() {
        let media = SensitiveMedia(backend: StubSensitiveBackend(enabled: true))
        #expect(!media.shouldCheck(kind: .image, isOwn: true))
        #expect(!media.shouldCheck(kind: .video, isOwn: true))
        #expect(!media.shouldCheck(kind: .audio, isOwn: false))
        #expect(!media.shouldCheck(kind: .file, isOwn: false))
        #expect(media.shouldCheck(kind: .image, isOwn: false))
        #expect(media.shouldCheck(kind: .video, isOwn: false))
    }

    @Test func sensitiveThumbnailCoversUntilRevealedAndRecoversOnHide() async throws {
        let backend = StubSensitiveBackend(enabled: true)
        backend.imageResult = .success(true)
        let media = SensitiveMedia(backend: backend)
        let source = "mxc://a/sensitive"

        // 判断完成前算盖住，避免先闪原图。
        #expect(media.isCovered(source: source, kind: .image, isOwn: false))
        #expect(media.coverVerdict(source: source, kind: .image, isOwn: false) == nil)

        let verdict = await media.checkThumbnail(try tinyImage(), for: source)
        #expect(verdict == .sensitive)
        #expect(media.isCovered(source: source, kind: .image, isOwn: false))
        #expect(media.coverVerdict(source: source, kind: .image, isOwn: false) == .sensitive)

        // 缓存命中，不再重复跑模型。
        _ = await media.checkThumbnail(try tinyImage(), for: source)
        #expect(backend.imageCalls == 1)

        // 用户点“查看”后放行。
        media.reveal(source)
        #expect(!media.isCovered(source: source, kind: .image, isOwn: false))

        // 退后台或上锁后重新盖上，并推进 revealGeneration。
        let before = media.revealGeneration
        media.hideAllRevealed()
        #expect(media.revealGeneration == before + 1)
        #expect(media.isCovered(source: source, kind: .image, isOwn: false))
    }

    @Test func failedAnalysisStaysDistinctFromSafeAndCovers() async throws {
        let backend = StubSensitiveBackend(enabled: true)
        backend.imageResult = .failure(StubAnalysisError.unavailable)
        let media = SensitiveMedia(backend: backend)
        let source = "mxc://a/broken"

        let verdict = await media.checkThumbnail(try tinyImage(), for: source)
        #expect(verdict == .failed)
        #expect(media.isCovered(source: source, kind: .image, isOwn: false))
        #expect(media.coverVerdict(source: source, kind: .image, isOwn: false) == .failed)
    }

    @Test func sensitiveVideoUpgradesSafeThumbnailVerdict() async throws {
        let backend = StubSensitiveBackend(enabled: true)
        backend.imageResult = .success(false)
        backend.videoFileResult = .success(true)
        let media = SensitiveMedia(backend: backend)
        let source = "mxc://a/video"

        let thumb = await media.checkThumbnail(try tinyImage(), for: source)
        #expect(thumb == .safe)
        #expect(!media.isCovered(source: source, kind: .video, isOwn: false))

        let video = await media.checkVideoFile(URL(fileURLWithPath: "/tmp/v.mov"), for: source)
        #expect(video == .sensitive)
        #expect(media.effectiveVerdict(for: source) == .sensitive)
        #expect(media.isCovered(source: source, kind: .video, isOwn: false))
    }

    @Test func clearDropsMemoryCacheAndRefreshPolicyUpdatesEnabled() async throws {
        let backend = StubSensitiveBackend(enabled: false)
        let media = SensitiveMedia(backend: backend)
        #expect(!media.isEnabled)

        let beforeGen = media.revealGeneration
        backend.enabled = true
        media.refreshPolicy()
        #expect(media.isEnabled)
        // 从关闭切到开启时推进 revealGeneration，让已打开的未检查预览收起。
        #expect(media.revealGeneration == beforeGen + 1)

        backend.imageResult = .success(false)
        _ = await media.checkThumbnail(try tinyImage(), for: "mxc://a/x")
        // 缩略图安全但原文件尚未检查：isFileCovered 仍为 true，防止导出未检查的原图。
        #expect(media.isFileCovered(source: "mxc://a/x", kind: .image, isOwn: false))
        _ = await media.checkImageFile(URL(fileURLWithPath: "/tmp/x.heic"), for: "mxc://a/x")
        #expect(!media.isFileCovered(source: "mxc://a/x", kind: .image, isOwn: false))

        backend.imageResult = .success(true)
        backend.imageFileResult = .success(false)
        _ = await media.checkThumbnail(try tinyImage(), for: "mxc://a/y")
        _ = await media.checkImageFile(URL(fileURLWithPath: "/tmp/y.heic"), for: "mxc://a/y")
        // 缩略图敏感但原图安全时，未点开前导出和分享仍保持拦截。
        #expect(media.isFileCovered(source: "mxc://a/y", kind: .image, isOwn: false))
        media.reveal("mxc://a/y")
        #expect(!media.isFileCovered(source: "mxc://a/y", kind: .image, isOwn: false))
        #expect(media.effectiveVerdict(for: "mxc://a/y") == .sensitive)

        media.clear()
        #expect(media.effectiveVerdict(for: "mxc://a/y") == nil)
        #expect(!media.isRevealed("mxc://a/y"))
    }

    @Test func livePhotoSensitiveVideoUpgradesPhotoVerdict() async {
        let backend = StubSensitiveBackend(enabled: true)
        backend.imageFileResult = .success(false)
        backend.videoFileResult = .success(true)
        let media = SensitiveMedia(backend: backend)
        let source = "mxc://a/live"

        let verdict = await media.checkLivePhoto(
            photo: URL(fileURLWithPath: "/tmp/p.heic"),
            video: URL(fileURLWithPath: "/tmp/p.mov"),
            for: source
        )
        #expect(verdict == .sensitive)
        #expect(media.effectiveVerdict(for: source) == .sensitive)
        #expect(media.isCovered(source: source, kind: .image, isOwn: false))
    }
}
