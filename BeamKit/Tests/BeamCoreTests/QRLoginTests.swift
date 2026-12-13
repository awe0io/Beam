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

    @Test func unknownModeIsRejected() {
        var writer = BitWriter()
        writer.write(0b0001, 4) // 数字模式：登录二维码不会用
        writer.write(3, 10)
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
