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

    /// 位数对、字符都合法（不代表密码对，对不对要服务器上的备份说了算）。
    public static func isComplete(_ text: String) -> Bool {
        count(text) == length && invalidCharacters(text).isEmpty
    }
}
