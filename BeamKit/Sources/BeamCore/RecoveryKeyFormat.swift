import Foundation

/// 聊天恢复密码（Matrix 恢复密钥）的输入整理。
///
/// 恢复密钥是 2 字节前缀 + 32 字节密钥 + 1 字节校验，Base58 编码后正好 48 个字符，
/// SDK 显示时每 4 个一组（`EsTc LW2K PGiF …`）。输入时照这个样子自动分组，看着像一把钥匙；
/// Base58 里没有 0、O、I、l，输到这几个多半是看错了，当场提示。
public enum RecoveryKeyFormat {
    public static let length = 48
    private static let alphabet = Set("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz")

    /// 去掉空白（空格、换行），每 4 个字符之间加一个空格。
    public static func grouped(_ text: String) -> String {
        let characters = text.filter { !$0.isWhitespace }
        var result = ""
        for (index, character) in characters.enumerated() {
            if index > 0, index.isMultiple(of: 4) { result.append(" ") }
            result.append(character)
        }
        return result
    }

    /// 不算空白有几个字符。
    public static func count(_ text: String) -> Int {
        text.filter { !$0.isWhitespace }.count
    }

    /// 不属于恢复密码的字符（去重，按出现顺序）。
    public static func invalidCharacters(_ text: String) -> [Character] {
        var seen: [Character] = []
        for character in text where !character.isWhitespace && !alphabet.contains(character) && !seen.contains(character) {
            seen.append(character)
        }
        return seen
    }

    /// 输错字符时具体说可能是哪个（#39 创意）：Base58 去掉了容易看混的 0、O、I、l。
    /// 别的字符（标点、中文）没有建议，返回 nil。
    public static func suggestion(for character: Character, locale: Locale? = nil) -> String? {
        switch character {
        case "0", "O": return localized("小写字母 o", locale: locale)
        case "I", "l": return localized("数字 1 或小写字母 i", locale: locale)
        default: return nil
        }
    }

    /// 从一大段文字里挑出恢复密码：存成文件的 .txt 整个拷过来、或者选了那个文件，里面有中文说明，
    /// 找“12 组每组 4 个”或者连着 48 个 Base58 字符的那一段。找不到返回 nil。
    public static func extract(from text: String) -> String? {
        let base58 = "[1-9A-HJ-NP-Za-km-z]"
        let patterns = [
            "(?<![1-9A-HJ-NP-Za-km-z])(\(base58){4}[ \t]){11}\(base58){4}(?![1-9A-HJ-NP-Za-km-z])",
            "(?<![1-9A-HJ-NP-Za-km-z])\(base58){48}(?![1-9A-HJ-NP-Za-km-z])",
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range, in: text)
            else { continue }
            return grouped(String(text[range]))
        }
        return nil
    }

    /// 位数对、字符都合法（不代表密码对，对不对要服务器上的备份说了算）。
    public static func isComplete(_ text: String) -> Bool {
        count(text) == length && invalidCharacters(text).isEmpty
    }

    /// 校验位对不对：恢复密码解开是 0x8B 0x01 + 32 字节密钥 + 1 字节校验（前面所有字节的异或），
    /// 所以整串异或起来是 0（Matrix 规范“Recovery key”）。相机扫的时候用它：认错一个字就不提交，接着扫。
    public static func hasValidChecksum(_ text: String) -> Bool {
        guard isComplete(text), let bytes = base58Decode(text.filter { !$0.isWhitespace }),
              bytes.count == 35, bytes[0] == 0x8B, bytes[1] == 0x01
        else { return false }
        return bytes.reduce(0, ^) == 0
    }

    /// 相机认出来的一行行字（按从上到下、从左到右排好）里找恢复密码：打印或抄在纸上时一般分三行，
    /// 中间可能夹着标题、说明。先挑只含恢复密码字符的行拼起来，再整段找；校验位不对返回 nil。
    public static func fromScan(_ lines: [String]) -> String? {
        let keyLines = lines
            .map { $0.filter { !$0.isWhitespace } }
            .filter { !$0.isEmpty && invalidCharacters($0).isEmpty }
        var candidates: [String] = []
        // 连着的几行拼起来正好 48 个字符（标题、页码这类杂行把它们隔开也没关系，按窗口找）。
        for start in keyLines.indices {
            var joined = ""
            for line in keyLines[start...] {
                joined += line
                if joined.count >= length { break }
            }
            if joined.count == length { candidates.append(joined) }
        }
        if let key = extract(from: lines.joined(separator: " ")) { candidates.append(key) }
        return candidates.lazy.map(grouped).first(where: hasValidChecksum)
    }

    private static func base58Decode(_ text: String) -> [UInt8]? {
        let digits = Array("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz")
        var bytes: [UInt8] = []
        for character in text {
            guard let value = digits.firstIndex(of: character) else { return nil }
            var carry = value
            for index in bytes.indices.reversed() {
                carry += Int(bytes[index]) * 58
                bytes[index] = UInt8(carry & 0xFF)
                carry >>= 8
            }
            while carry > 0 {
                bytes.insert(UInt8(carry & 0xFF), at: 0)
                carry >>= 8
            }
        }
        let zeros = text.prefix { $0 == "1" }.count
        return Array(repeating: 0, count: zeros) + bytes
    }
}

