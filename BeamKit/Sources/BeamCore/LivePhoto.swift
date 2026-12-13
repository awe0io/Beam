import CommonCrypto
import CryptoKit
import Foundation
import Security

/// 实况照片（Live Photo）怎么在 Matrix 上发：Matrix 没有标准格式，我们发一条普通的 `m.image`
/// （别的客户端照样当静态照片显示），在消息内容里多放一个字段带上配对的视频：
///
/// ```json
/// "io.awe0.beam.live_photo": {
///   "file": { 加密后的视频，格式同 m.video 的 file（EncryptedFile v2） },
///   "info": { "mimetype": "video/quicktime", "size": 1234567 }
/// }
/// ```
///
/// 消息本身在加密房间里是端到端加密的，视频的密钥在这个字段里，服务器看不到。
/// 视频得自己加密再上传（SDK 的 `uploadMedia` 传的是原样的数据）。
public enum LivePhotoContent {
    public static let key = "io.awe0.beam.live_photo"

    /// 发送时放进 `m.image` 内容的附加字段（JSON 对象的字符串）。
    public static func extraContentJSON(video: EncryptedMedia, url: String, mimeType: String) throws -> String {
        let object: [String: Any] = [
            key: [
                "file": video.encryptedFile(url: url),
                "info": ["mimetype": mimeType, "size": video.ciphertext.count],
            ],
        ]
        return String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }

    /// 从收到的事件 JSON（整条事件，`content` 在里面）里找配对视频；没有或格式不对就是 nil。
    public static func video(inEventJSON json: String) -> LivePhotoVideo? {
        guard
            let event = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
            let content = event["content"] as? [String: Any],
            let live = content[key] as? [String: Any],
            let file = live["file"] as? [String: Any],
            file["url"] is String,
            let source = try? JSONSerialization.data(withJSONObject: ["file": file], options: [.sortedKeys])
        else { return nil }
        let info = live["info"] as? [String: Any]
        return LivePhotoVideo(
            mimeType: info?["mimetype"] as? String,
            size: (info?["size"] as? NSNumber)?.int64Value,
            source: String(decoding: source, as: UTF8.self)
        )
    }
}

/// 收到的实况照片里配对的那段视频。
public struct LivePhotoVideo: Sendable, Equatable, Hashable {
    public var mimeType: String?
    public var size: Int64?
    /// SDK 的媒体来源（JSON，含解密用的密钥），下载时交回给 SDK，它负责解密、校验。
    public var source: String

    public init(mimeType: String?, size: Int64?, source: String) {
        self.mimeType = mimeType
        self.size = size
        self.source = source
    }
}

extension Attachment {
    /// 实况照片的视频当成一个附件，好用同一套下载。文件名和照片同名、扩展名换成 .mov。
    public var livePhotoVideoAttachment: Attachment? {
        guard let video = livePhotoVideo else { return nil }
        let base = (filename as NSString).deletingPathExtension
        return Attachment(
            kind: .video, filename: (base.isEmpty ? "LivePhoto" : base) + ".mov",
            mimeType: video.mimeType, size: video.size, source: video.source)
    }
}

/// 按 Matrix 的附件加密规范（AES-256-CTR，见规范 “Sending encrypted attachments”）加密一段数据。
public struct EncryptedMedia: Sendable {
    public let ciphertext: Data
    let key: Data
    let iv: Data

    /// 随机密钥和 IV（IV 后 8 字节为 0，计数器从那里开始）。
    public static func encrypt(_ plaintext: Data) throws -> EncryptedMedia {
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        var iv = Data(count: 16)
        let status = iv.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 8, $0.baseAddress!) }
        guard status == errSecSuccess else { throw ChatServiceError.failed("没法加密实况照片的视频") }
        return try encrypt(plaintext, key: key, iv: iv)
    }

    static func encrypt(_ plaintext: Data, key: Data, iv: Data) throws -> EncryptedMedia {
        EncryptedMedia(ciphertext: try aesCTR(plaintext, key: key, iv: iv), key: key, iv: iv)
    }

    /// AES-CTR 加密和解密是同一个运算。
    static func aesCTR(_ input: Data, key: Data, iv: Data) throws -> Data {
        var cryptor: CCCryptorRef?
        let created = key.withUnsafeBytes { keyBytes in
            iv.withUnsafeBytes { ivBytes in
                CCCryptorCreateWithMode(
                    CCOperation(kCCEncrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES), CCPadding(ccNoPadding),
                    ivBytes.baseAddress, keyBytes.baseAddress, key.count, nil, 0, 0, 0, &cryptor)
            }
        }
        guard created == kCCSuccess, let cryptor else { throw ChatServiceError.failed("没法加密实况照片的视频") }
        defer { CCCryptorRelease(cryptor) }
        var output = Data(count: input.count)
        var moved = 0
        let updated = input.withUnsafeBytes { inBytes in
            output.withUnsafeMutableBytes { outBytes in
                CCCryptorUpdate(cryptor, inBytes.baseAddress, input.count, outBytes.baseAddress, input.count, &moved)
            }
        }
        guard updated == kCCSuccess, moved == input.count else { throw ChatServiceError.failed("没法加密实况照片的视频") }
        return output
    }

    /// 规范里的 EncryptedFile（v2）。
    public func encryptedFile(url: String) -> [String: Any] {
        [
            "url": url,
            "key": [
                "kty": "oct",
                "key_ops": ["encrypt", "decrypt"],
                "alg": "A256CTR",
                "k": Self.base64URL(key),
                "ext": true,
            ],
            "iv": Self.unpadded(iv.base64EncodedString()),
            "hashes": ["sha256": Self.unpadded(Data(SHA256.hash(data: ciphertext)).base64EncodedString())],
            "v": "v2",
        ]
    }

    static func unpadded(_ base64: String) -> String {
        String(base64.prefix { $0 != "=" })
    }

    static func base64URL(_ data: Data) -> String {
        unpadded(data.base64EncodedString())
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
    }
}
