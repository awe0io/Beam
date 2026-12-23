import BeamCore
import CoreGraphics
import Foundation

/// 气泡和“照片和文件”里解码好的小图，所有会话共用：退出会话再进来不用重新解密、解码，图片直接在。
/// 只在内存，退出登录清空；最多 200 张、96 MB，内存紧时系统也会清。
@MainActor
enum ThumbnailCache {
    private static let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 200
        cache.totalCostLimit = 96 * 1024 * 1024
        return cache
    }()

    /// 清一次加一：清之前就开始解码的，晚到了不再写进来（不把上一个账号的图留给下一个）。
    private(set) static var generation = 0

    static func image(for attachment: Attachment) -> CGImage? {
        cache.object(forKey: attachment.source as NSString)
    }

    static func store(_ image: CGImage, for attachment: Attachment, generation: Int) {
        guard generation == self.generation else { return }
        cache.setObject(image, forKey: attachment.source as NSString, cost: image.bytesPerRow * image.height)
    }

    static func clear() {
        generation += 1
        cache.removeAllObjects()
    }
}
