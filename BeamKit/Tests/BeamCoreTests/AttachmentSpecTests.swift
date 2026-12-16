import Foundation
import Testing
@testable import BeamCore

@Suite struct AttachmentSpecTests {
    private func attachment(_ kind: ChatMessage.AttachmentKind, _ filename: String, mime: String? = nil,
                            size: Int64? = nil, width: Int? = nil, height: Int? = nil) -> BeamCore.Attachment {
        BeamCore.Attachment(kind: kind, filename: filename, mimeType: mime, size: size, width: width, height: height, source: "{}")
    }

    @Test func photoShowsFormatAndSize() {
        #expect(attachment(.image, "IMG_0001.HEIC", size: 2_400_000).specLabel == "HEIC · 2.4 MB")
        #expect(attachment(.image, "photo", mime: "image/jpeg", size: 980).specLabel == "JPEG · 980 B")
    }

    @Test func videoShowsResolution() {
        #expect(attachment(.video, "clip.mov", size: 1_200_000_000, width: 3840, height: 2160).specLabel == "MOV · 4K · 1.2 GB")
        // 竖拍按短边算。
        #expect(attachment(.video, "v.mp4", width: 1080, height: 1920).specLabel == "MP4 · 1080p")
        #expect(attachment(.video, "small.mov", width: 640, height: 360).specLabel == "MOV")
    }

    @Test func nothingKnownGivesNil() {
        #expect(attachment(.image, "noextension").specLabel == nil)
        #expect(attachment(.image, "weird.名字").specLabel == nil)
    }

    @Test func myDevicesSubtitle() {
        let devices = [
            AccountDevice(id: "A", name: "Beam iPhone"),
            AccountDevice(id: "B", name: "Beam Mac"),
            AccountDevice(id: "C", name: "Beam iPhone"),
        ]
        #expect(MyDevicesSubtitle.text(devices: devices, uploadProgress: nil) == "3 台设备 · iPhone、Mac")
        #expect(MyDevicesSubtitle.text(devices: devices, uploadProgress: 0.687) == "加密传送中 · 68%")
        #expect(MyDevicesSubtitle.text(devices: nil, uploadProgress: nil) == nil)
        #expect(MyDevicesSubtitle.text(devices: [AccountDevice(id: "X", name: "Element Desktop")], uploadProgress: nil) == "1 台设备 · Element Desktop")
    }

    @Test func recoveryKeySuggestions() {
        #expect(RecoveryKeyFormat.suggestion(for: "0") == "小写字母 o")
        #expect(RecoveryKeyFormat.suggestion(for: "l") == "数字 1 或小写字母 i")
        #expect(RecoveryKeyFormat.suggestion(for: "，") == nil)
    }
}
