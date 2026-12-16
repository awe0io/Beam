import Foundation

/// 聊天列表头像的内存缓存：滚出去再滚回来、列表刷新时不用再问 SDK（它从本机加密库读，也要一会儿），不闪。
/// 只在内存，退出登录清空。
@MainActor
enum AvatarCache {
    private static let cache: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.countLimit = 300
        return cache
    }()

    static func data(for url: String) -> Data? {
        cache.object(forKey: url as NSString) as Data?
    }

    static func store(_ data: Data, for url: String) {
        cache.setObject(data as NSData, forKey: url as NSString)
    }

    static func clear() {
        cache.removeAllObjects()
    }
}
