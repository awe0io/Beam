import Foundation

/// 照片、视频气泡角上的原画质规格（#39 创意）：“HEIC · 12.4 MB”“MOV · 4K · 1.2 GB”。
/// 让人一眼看出发的是原文件，不是压过的。
extension Attachment {
    public var specLabel: String? {
        var parts: [String] = []
        if let format = formatName { parts.append(format) }
        if kind == .video, let resolution = Self.resolutionName(width: width, height: height) { parts.append(resolution) }
        if let size { parts.append(FileSize.string(bytes: size)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 格式名：先看扩展名（HEIC、DNG、MOV），没有再看 MIME。
    var formatName: String? {
        if let dot = filename.lastIndex(of: "."), filename.index(after: dot) < filename.endIndex {
            let ext = filename[filename.index(after: dot)...]
            if (2...5).contains(ext.count), ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
                return ext.uppercased()
            }
        }
        guard let mimeType, let subtype = mimeType.split(separator: "/").last.map(String.init)?.lowercased() else { return nil }
        let known = ["jpeg": "JPEG", "heic": "HEIC", "heif": "HEIF", "png": "PNG", "gif": "GIF", "webp": "WEBP",
                     "quicktime": "MOV", "mp4": "MP4", "x-m4v": "M4V", "x-adobe-dng": "DNG"]
        return known[subtype]
    }

    /// 视频的清晰度：按短边算（竖拍的 4K 也是 4K）；720p 以下不写。
    static func resolutionName(width: Int?, height: Int?) -> String? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        let short = min(width, height), long = max(width, height)
        switch (short, long) {
        case (_, 7680...): return "8K"
        case (2160..., _), (_, 3840...): return "4K"
        case (1440..., _): return "1440p"
        case (1080..., _): return "1080p"
        case (720..., _): return "720p"
        default: return nil
        }
    }
}

/// “我的设备”会话的副标题（#39 创意）：“2 台设备 · iPhone、Mac”，正在传时“加密传送中 · 68%”。
public enum MyDevicesSubtitle {
    public static func text(devices: [AccountDevice]?, uploadProgress: Double?, locale: Locale? = nil) -> String? {
        if let uploadProgress {
            return localized("加密传送中 · \(Int((min(max(uploadProgress, 0), 1) * 100).rounded(.down)))%", locale: locale)
        }
        guard let devices, !devices.isEmpty else { return nil }
        var kinds: [String] = []
        for device in devices {
            let kind = Self.kind(of: device)
            if !kinds.contains(kind) { kinds.append(kind) }
        }
        let shown = kinds.prefix(3).joined(separator: localized("、", locale: locale))
            + (kinds.count > 3 ? localized(" 等", locale: locale) : "")
        return localized("\(devices.count) 台设备 · \(shown)", locale: locale)
    }

    /// 设备是什么：名字里有 iPhone、iPad、Mac、Windows 的归成这几类，别的用名字本身。
    static func kind(of device: AccountDevice) -> String {
        let name = device.displayName
        for kind in ["iPhone", "iPad", "Mac", "Windows", "Android"] where name.localizedCaseInsensitiveContains(kind) {
            return kind
        }
        return name
    }
}
