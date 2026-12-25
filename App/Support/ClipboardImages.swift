import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// 从系统剪贴板直接取原图发送（“我的设备”和普通加密会话都能一键把刚截的图、拷贝的照片发出去）。
///
/// - 检测有没有图片只看剪贴板元信息（iOS 的 `hasImages` / `changeCount`），不读内容，不会在用户没点之前弹出系统的“允许粘贴”提示。
/// - 取图优先拿剪贴板里的原始字节（HEIC、JPEG、GIF、PNG、WebP 原样落盘，不重压）；只有剪贴板只给了未压缩位图（如 macOS 截图的 TIFF）时才无损写成 PNG。
enum ClipboardImages {
    private static let ignoredKey = "ignoredClipboardImageChangeCount"

    /// 优先保留原字节的图片类型。
    private static let rawImageTypes: [UTType] = [.heic, .heif, .gif, .png, .jpeg, .webP]

    struct Payload: Sendable {
        let data: Data
        let filename: String
    }

    @MainActor
    static var changeCount: Int {
        #if os(iOS)
        UIPasteboard.general.changeCount
        #else
        NSPasteboard.general.changeCount
        #endif
    }

    /// 剪贴板里现在有没有图片（只看类型元信息，不触发 iOS 粘贴横幅）。
    @MainActor
    static var hasImage: Bool {
        #if os(iOS)
        return UIPasteboard.general.hasImages
        #else
        return NSPasteboard.general.pasteboardItems?.contains { imageType(of: $0) != nil } ?? false
        #endif
    }

    /// 有没有还没处理过（没发过、也没点叉关掉过）的剪贴板图片。
    @MainActor
    static var hasUnhandledImage: Bool {
        guard hasImage else { return false }
        let ignored = UserDefaults.standard.object(forKey: ignoredKey) as? Int
        return changeCount != ignored
    }

    @MainActor
    static func markCurrentHandled() {
        UserDefaults.standard.set(changeCount, forKey: ignoredKey)
    }

    /// 用户明确点“发送 / 粘贴图片”时才调：从剪贴板读出图片原始字节。读到了才记成处理过：
    /// iOS 弹“允许粘贴”时点了“不允许”读出来是空的，横幅留着，还能再点（Gemini 第二轮审查）。
    @MainActor
    static func readPayloads() -> [Payload] {
        #if os(iOS)
        let payloads = readIOSPayloads()
        #else
        let payloads = readMacPayloads()
        #endif
        if !payloads.isEmpty { markCurrentHandled() }
        return payloads
    }

    /// 把读出的图片字节写进临时发送目录（后台线程调）。
    /// 写到一半失败：已经写好的删掉，不留在临时目录里（第二轮审查）。
    static func stage(_ payloads: [Payload]) throws -> [URL] {
        var folders: [URL] = []
        var urls: [URL] = []
        do {
            for payload in payloads {
                let folder = try OutgoingFiles.stagingFolder()
                folders.append(folder)
                let destination = folder.appending(path: payload.filename)
                try payload.data.write(to: destination, options: .atomic)
                urls.append(destination)
            }
        } catch {
            // 每张一个 Outgoing/<UUID>/，都是这里刚建的。
            for folder in folders { try? FileManager.default.removeItem(at: folder) }
            throw error
        }
        return urls
    }

    #if os(iOS)
    @MainActor
    private static func readIOSPayloads() -> [Payload] {
        let pasteboard = UIPasteboard.general
        let count = pasteboard.numberOfItems
        guard count > 0 else { return [] }
        var payloads: [Payload] = []
        for index in 0..<count {
            let itemSet = IndexSet(integer: index)
            let typeIDs = pasteboard.types(forItemSet: itemSet)?.first ?? []
            if let matched = bestImageType(in: typeIDs),
               let raw = pasteboard.data(forPasteboardType: matched.identifier, inItemSet: itemSet)?.first,
               let payload = makePayload(data: raw, type: matched, index: payloads.count) {
                payloads.append(payload)
            }
        }
        if payloads.isEmpty, let images = pasteboard.images {
            for (index, image) in images.enumerated() {
                if let png = image.pngData() {
                    payloads.append(Payload(data: png, filename: filename(index: index, ext: "png")))
                }
            }
        }
        return payloads
    }
    #else
    @MainActor
    private static func readMacPayloads() -> [Payload] {
        guard let items = NSPasteboard.general.pasteboardItems else { return [] }
        var payloads: [Payload] = []
        for item in items {
            guard let matched = imageType(of: item),
                  let raw = item.data(forType: NSPasteboard.PasteboardType(matched.identifier)),
                  let payload = makePayload(data: raw, type: matched, index: payloads.count) else { continue }
            payloads.append(payload)
        }
        return payloads
    }

    /// 这一项是单独拷贝的图片时，用哪种类型读；不是图片是 nil。只看类型，不读内容。
    /// - 富文本拷贝常附带 RTF，不算。
    /// - 在访达里拷贝文件（什么文件都一样），系统会附上它的图标（icns、TIFF）：那不是图片，发出去就是一个图标。
    ///   带着文件地址的只认 HEIC、JPEG 这类图片本身的数据。
    static func imageType(of item: NSPasteboardItem) -> UTType? {
        if item.types.contains(.rtf) || item.types.contains(.rtfd) { return nil }
        let identifiers = item.types.map(\.rawValue)
        if item.types.contains(.fileURL) {
            return rawImageTypes.first { identifiers.contains($0.identifier) }
        }
        return bestImageType(in: identifiers)
    }
    #endif

    private static func bestImageType(in identifiers: [String]) -> UTType? {
        for preferred in rawImageTypes where identifiers.contains(preferred.identifier) {
            return preferred
        }
        for id in identifiers {
            if let type = UTType(id), type.conforms(to: .image) {
                return type
            }
        }
        return nil
    }

    private static func makePayload(data: Data, type: UTType, index: Int) -> Payload? {
        guard !data.isEmpty else { return nil }
        // TIFF（常见于 macOS 截图缓存）体积几十 MB 且部分客户端不直接内联预览，无损转成 PNG。
        if type.conforms(to: .tiff), let png = losslessPNG(from: data) {
            return Payload(data: png, filename: filename(index: index, ext: "png"))
        }
        let ext = type.preferredFilenameExtension ?? "png"
        return Payload(data: data, filename: filename(index: index, ext: ext))
    }

    private static func filename(index: Int, ext: String) -> String {
        index == 0 ? String(localized: "粘贴的图片.\(ext)") : String(localized: "粘贴的图片-\(index + 1).\(ext)")
    }

    private static func losslessPNG(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
        CGImageDestinationAddImage(destination, cgImage, properties)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return out as Data
    }
}

/// 输入栏上方的一条快捷提示：剪贴板里有刚截的图或拷贝的照片时，点一下“发送”就原样发出；点叉忽略这一张。
struct ClipboardImageBanner: View {
    let isEnabled: Bool
    let onSend: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isAvailable = false

    var body: some View {
        Group {
            if isEnabled, isAvailable {
                HStack(spacing: 10) {
                    Image(systemName: "photo.on.rectangle")
                        .font(.footnote)
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                    Text("剪贴板里有图片")
                        .font(.footnote.weight(.medium))
                    Spacer(minLength: 0)
                    Button("发送") {
                        isAvailable = false
                        onSend()
                    }
                    // 卡片里的按钮用普通样式，不另起一块玻璃。
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .accessibilityIdentifier("clipboard-image-send")
                    Button {
                        ClipboardImages.markCurrentHandled()
                        isAvailable = false
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.beamSecondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("忽略剪贴板里的图片")
                }
                .padding(.leading, 14)
                .frame(minHeight: 44)
                .noticeCard()
                .padding(.horizontal, 12)
                .transition(.opacity)
            }
        }
        .animation(Motion.snappy(reduceMotion), value: isAvailable && isEnabled)
        .onAppear(perform: refresh)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refresh() }
        }
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in
            refresh()
        }
        #else
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
        #endif
    }

    private func refresh() {
        isAvailable = ClipboardImages.hasUnhandledImage
    }
}
