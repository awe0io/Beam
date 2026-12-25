import AppKit
import Testing
import UniformTypeIdentifiers
@testable import Beam

/// 剪贴板里哪些算“图片”，用哪种类型读（只看类型）。
@MainActor @Suite struct ClipboardImagesTests {
    private func item(_ types: [NSPasteboard.PasteboardType]) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        for type in types { item.setData(Data([1]), forType: type) }
        return item
    }

    private func pasteboardType(_ type: UTType) -> NSPasteboard.PasteboardType { .init(type.identifier) }

    @Test func copiedPictureUsesItsOriginalData() {
        #expect(ClipboardImages.imageType(of: item([.tiff, .png])) == .png)
        #expect(ClipboardImages.imageType(of: item([.tiff])) == .tiff)
    }

    /// 在访达里拷贝文件，剪贴板里是文件地址、文件名和它的图标（icns、TIFF）：不能把图标当图片发出去。
    @Test func fileCopiedInFinderIsNotAPicture() {
        #expect(ClipboardImages.imageType(of: item([.fileURL, .string, pasteboardType(.icns), .tiff])) == nil)
    }

    @Test func pictureWithAFileAddressKeepsItsOwnData() {
        #expect(ClipboardImages.imageType(of: item([.fileURL, pasteboardType(.heic), .tiff])) == .heic)
    }

    @Test func richTextIsNotAPicture() {
        #expect(ClipboardImages.imageType(of: item([.rtf, .tiff])) == nil)
    }
}
