import Foundation

// 扫码登录电脑（MSC4108）：电脑显示二维码，已登录的手机扫码授权。见 docs/M2.md §1。

/// 电脑这边（新设备）走到哪一步了。
public enum QRLoginStep: Sendable, Equatable {
    /// 正在连服务器、准备二维码。
    case preparing
    /// 二维码出来了：内容是二进制，直接喂给二维码生成器。
    case showQRCode(Data)
    /// 手机扫到了：手机上会显示两位数核对码，在电脑上输入。
    case enterCheckCode
    /// 核对码对上了，等手机上在浏览器里点“允许”。`userCode` 是审批页上会出现的设备码，两边核对用。
    case waitingForApproval(userCode: String)
    /// 手机同意了，正在拿密钥（交叉签名和聊天记录备份），拿完就登录好了。
    case syncing
}

/// 手机这边（给电脑授权）走到哪一步了。
public enum QRGrantStep: Sendable, Equatable {
    /// 正在和电脑建加密连接。
    case connecting
    /// 显示两位数核对码让用户在电脑上输入，保留前导零（“07”）。
    case showCheckCode(String)
    /// 核对码对上了：在浏览器里打开审批页点“允许”。
    case approveInBrowser(URL)
    /// 电脑已获准登录，正在把密钥传给它。
    case syncing
    /// 电脑登录好了。
    case done
}

/// 扫码登录哪一步出了错，`message` 是给用户看的一句人话。
public struct QRLoginError: Error, Sendable, Equatable {
    public let message: String
    /// 用户自己取消的（关掉页面、点了取消）：不用再提示。
    public let isCancelled: Bool

    public init(_ message: String, isCancelled: Bool = false) {
        self.message = message
        self.isCancelled = isCancelled
    }

    public static var cancelled: QRLoginError { QRLoginError(localized("已取消"), isCancelled: true) }
    public static var notLoginCode: QRLoginError {
        QRLoginError(localized("这不是电脑登录的二维码。在电脑上打开 Beam，选“用手机扫码登录”"))
    }
}

/// 手机给电脑授权的一次过程（扫到二维码后开始）。
public protocol QRGrant: AnyObject, Sendable {
    /// 进度，只能有一个人订阅。
    var steps: AsyncStream<QRGrantStep> { get }
    /// 等整个过程结束，出错抛 `QRLoginError`。
    func wait() async throws
    /// 审批页已经在浏览器里打开了：让手机这边接着往下走（不调会一直卡住）。
    func continueAfterOpeningBrowser() async throws
    /// 中途放弃（关掉页面）。可以重复调。
    func cancel()
}

/// 从相机读到的二维码原始数据里取出内容字节。
///
/// 扫码登录的二维码是二进制（里面有公钥），系统给的字符串会把它弄坏，只能拿 `CIQRCodeDescriptor`
/// 纠错后的原始数据自己按 QR 规范拆：每段是 4 位模式 + 字符数 + 内容，遇到结束符（0000）或数据用完为止。
/// 支持字节、字母数字、数字三种模式（照 Element X 的 `AVMetadataMachineReadableCodeObject+qrBinaryValue`，
/// 自己重写成按位读，不会在数据不够时越界）。一个码里可以混着用：好友二维码的网址末尾是一串数字
/// （账户 ID 默认是 `b` + 7 位数字），有的生成器为了省地方会把那一段单独编成数字模式。
public enum QRPayload {
    public static func decode(_ payload: Data, symbolVersion: Int) -> Data? {
        var reader = BitReader(payload)
        var output = Data()
        while reader.remaining >= 4 {
            guard let mode = reader.read(4) else { return nil }
            switch mode {
            case 0b0000:
                return output
            case 0b0100:
                guard let count = reader.read(symbolVersion > 9 ? 16 : 8) else { return nil }
                for _ in 0..<count {
                    guard let byte = reader.read(8) else { return nil }
                    output.append(UInt8(byte))
                }
            case 0b0010:
                guard let count = reader.read(symbolVersion > 26 ? 13 : symbolVersion > 9 ? 11 : 9),
                      let text = alphanumeric(&reader, count: count) else { return nil }
                output.append(contentsOf: text)
            case 0b0001:
                guard let count = reader.read(symbolVersion > 26 ? 14 : symbolVersion > 9 ? 12 : 10),
                      let digits = numeric(&reader, count: count) else { return nil }
                output.append(contentsOf: digits)
            case 0b0111:
                // ECI 指定字符集：只跳过它的编号，内容按字节原样取。
                guard let first = reader.read(8) else { return nil }
                if first & 0x80 != 0 {
                    guard reader.read(first & 0x40 == 0 ? 8 : 16) != nil else { return nil }
                }
            default:
                return nil
            }
        }
        return output
    }

    private static let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:".utf8)

    private static func alphanumeric(_ reader: inout BitReader, count: Int) -> [UInt8]? {
        var output: [UInt8] = []
        var left = count
        while left >= 2 {
            guard let pair = reader.read(11), pair / 45 < 45 else { return nil }
            output.append(alphabet[pair / 45])
            output.append(alphabet[pair % 45])
            left -= 2
        }
        if left == 1 {
            guard let single = reader.read(6), single < 45 else { return nil }
            output.append(alphabet[single])
        }
        return output
    }

    /// 每 3 个数字占 10 位，最后剩 2 个占 7 位、剩 1 个占 4 位。
    private static func numeric(_ reader: inout BitReader, count: Int) -> [UInt8]? {
        var output: [UInt8] = []
        var left = count
        while left > 0 {
            let width = min(left, 3)
            guard let value = reader.read([4, 7, 10][width - 1]) else { return nil }
            let digits = String(value)
            guard digits.count <= width else { return nil }
            // 存的是数值，前面的零要补回来（“007”存成 7）。
            output.append(contentsOf: repeatElement(UInt8(ascii: "0"), count: width - digits.count))
            output.append(contentsOf: digits.utf8)
            left -= width
        }
        return output
    }

    private struct BitReader {
        private let bytes: [UInt8]
        private var position = 0

        init(_ data: Data) {
            bytes = Array(data)
        }

        var remaining: Int { bytes.count * 8 - position }

        /// 读 `count` 位（最多 16），不够就是 nil。
        mutating func read(_ count: Int) -> Int? {
            guard count <= remaining else { return nil }
            var value = 0
            for _ in 0..<count {
                let bit = (bytes[position / 8] >> (7 - position % 8)) & 1
                value = value << 1 | Int(bit)
                position += 1
            }
            return value
        }
    }
}
