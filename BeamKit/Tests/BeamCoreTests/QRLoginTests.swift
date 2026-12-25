import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Testing
@testable import BeamCore

/// 按 QR 规范拼一段纠错后的原始数据（模式 + 字符数 + 内容 + 结束符 + 补齐字节），给解码器吃。
private struct BitWriter {
    private(set) var bits: [UInt8] = []

    mutating func write(_ value: Int, _ count: Int) {
        for index in stride(from: count - 1, through: 0, by: -1) {
            bits.append(UInt8((value >> index) & 1))
        }
    }

    /// 补到整字节，再加 QR 的填充字节（0xEC、0x11 交替），模拟扫到的整块数据。
    func data(padTo length: Int) -> Data {
        var bits = bits
        while bits.count % 8 != 0 { bits.append(0) }
        var bytes: [UInt8] = stride(from: 0, to: bits.count, by: 8).map { start in
            bits[start..<start + 8].reduce(0) { $0 << 1 | $1 }
        }
        var pad: UInt8 = 0xEC
        while bytes.count < length {
            bytes.append(pad)
            pad = pad == 0xEC ? 0x11 : 0xEC
        }
        return Data(bytes)
    }
}

@Suite struct QRPayloadTests {
    @Test func binaryKeepsEveryByte() {
        // 二进制里有 0x00、0xFF 这种按字符串读会坏掉的字节。
        let content: [UInt8] = [0x4D, 0x41, 0x54, 0x52, 0x49, 0x58, 0x00, 0xFF, 0x02, 0x80]
        var writer = BitWriter()
        writer.write(0b0100, 4)
        writer.write(content.count, 8)
        for byte in content { writer.write(Int(byte), 8) }
        writer.write(0, 4)
        #expect(QRPayload.decode(writer.data(padTo: 34), symbolVersion: 2) == Data(content))
    }

    @Test func largeVersionsUseSixteenBitCounts() {
        let content = [UInt8](repeating: 0xA5, count: 300)
        var writer = BitWriter()
        writer.write(0b0100, 4)
        writer.write(content.count, 16)
        for byte in content { writer.write(Int(byte), 8) }
        writer.write(0, 4)
        #expect(QRPayload.decode(writer.data(padTo: 400), symbolVersion: 12) == Data(content))
    }

    @Test func endsWithoutTerminatorWhenDataIsFull() {
        // 数据刚好写满，后面没有地方放结束符。
        var writer = BitWriter()
        writer.write(0b0100, 4)
        writer.write(1, 8)
        writer.write(0x7F, 8)
        #expect(QRPayload.decode(writer.data(padTo: 0), symbolVersion: 1) == Data([0x7F]))
    }

    @Test func alphanumericSegment() {
        // "AB1" = (10*45+11) 用 11 位，"1" 用 6 位。
        var writer = BitWriter()
        writer.write(0b0010, 4)
        writer.write(3, 9)
        writer.write(10 * 45 + 11, 11)
        writer.write(1, 6)
        writer.write(0, 4)
        #expect(QRPayload.decode(writer.data(padTo: 10), symbolVersion: 1) == Data("AB1".utf8))
    }

    @Test func skipsECIDesignator() {
        var writer = BitWriter()
        writer.write(0b0111, 4)
        writer.write(26, 8) // UTF-8
        writer.write(0b0100, 4)
        writer.write(2, 8)
        writer.write(0x01, 8)
        writer.write(0x02, 8)
        writer.write(0, 4)
        #expect(QRPayload.decode(writer.data(padTo: 10), symbolVersion: 1) == Data([0x01, 0x02]))
    }

    @Test func truncatedDataIsRejected() {
        var writer = BitWriter()
        writer.write(0b0100, 4)
        writer.write(5, 8)
        writer.write(0x01, 8)
        #expect(QRPayload.decode(writer.data(padTo: 0), symbolVersion: 1) == nil)
    }

    @Test func numericSegmentKeepsLeadingZeros() {
        // "007" 用 10 位，"05" 用 7 位。
        var writer = BitWriter()
        writer.write(0b0001, 4)
        writer.write(5, 10)
        writer.write(7, 10)
        writer.write(5, 7)
        writer.write(0, 4)
        #expect(QRPayload.decode(writer.data(padTo: 10), symbolVersion: 1) == Data("00705".utf8))
    }

    /// 好友二维码：网址按字节、账户 ID 末尾那串数字按数字模式分开编。
    @Test func byteThenNumericSegments() {
        let prefix = Array("https://beam.awe0.com/u/b".utf8)
        var writer = BitWriter()
        writer.write(0b0100, 4)
        writer.write(prefix.count, 8)
        for byte in prefix { writer.write(Int(byte), 8) }
        writer.write(0b0001, 4)
        writer.write(7, 10)
        writer.write(123, 10)
        writer.write(456, 10)
        writer.write(7, 4)
        writer.write(0, 4)
        #expect(QRPayload.decode(writer.data(padTo: 44), symbolVersion: 3) == Data("https://beam.awe0.com/u/b1234567".utf8))
    }

    @Test func numericOutOfRangeIsRejected() {
        // 10 位能写到 1023，三个数字最多 999。
        var writer = BitWriter()
        writer.write(0b0001, 4)
        writer.write(3, 10)
        writer.write(1000, 10)
        #expect(QRPayload.decode(writer.data(padTo: 4), symbolVersion: 1) == nil)
    }

    /// “我的二维码”用的系统生成器编出来的码，识别后要能原样拆回来（它怎么分段文档没写，直接拿它生成的试）。
    @Test(arguments: [
        "https://beam.awe0.com/u/b1234567",
        "https://beam.awe0.com/u/b0070080",
        "https://matrix.to/#/@demo:example.com",
        "1234567890123",
    ])
    func systemGeneratedCodeRoundTrips(_ text: String) throws {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        let code = try #require(filter.outputImage).transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        // 四周留够白边，识别器才认。
        let image = code.composited(over: CIImage(color: .white).cropped(to: code.extent.insetBy(dx: -60, dy: -60)))
        let detector = try #require(CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: nil))
        let feature = try #require(detector.features(in: image).first as? CIQRCodeFeature)
        let descriptor = try #require(feature.symbolDescriptor)
        let payload = descriptor.errorCorrectedPayload
        print("系统生成的码 \(text)：", payload.map { String($0, radix: 16) }.joined(separator: " "))
        #expect(QRPayload.decode(payload, symbolVersion: descriptor.symbolVersion) == Data(text.utf8))
    }

    @Test func unknownModeIsRejected() {
        var writer = BitWriter()
        writer.write(0b1000, 4) // 日文汉字模式：登录码和好友的网址都不会用
        writer.write(3, 8)
        #expect(QRPayload.decode(writer.data(padTo: 4), symbolVersion: 1) == nil)
    }
}

@Suite struct QRLoginSupportTests {
    @Test func needsDeviceAuthorizationAndDeviceCodeGrant() {
        let grant = "urn:ietf:params:oauth:grant-type:device_code"
        #expect(MatrixAccountClient.supportsDeviceGrant([
            "device_authorization_endpoint": "https://beam.awe0.com/_tuwunel/oidc/device",
            "grant_types_supported": ["authorization_code", "refresh_token", grant],
        ]))
        #expect(!MatrixAccountClient.supportsDeviceGrant([
            "grant_types_supported": ["authorization_code", grant],
        ]))
        #expect(!MatrixAccountClient.supportsDeviceGrant([
            "device_authorization_endpoint": "https://beam.awe0.com/_tuwunel/oidc/device",
            "grant_types_supported": ["authorization_code"],
        ]))
    }
}
