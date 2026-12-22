/// 没有头像时首字圆的颜色：按稳定哈希挑，跨启动、App 和通知扩展里都一样。
public enum AvatarSeed {
    /// 调色板的颜色数（App 和通知扩展各自按这个顺序配色：蓝、靛、紫、粉、橙、绿、青）。
    public static let colorCount = 7

    public static func colorIndex(for seed: String) -> Int {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in seed.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return Int(hash % UInt64(colorCount))
    }

    /// 圆里写的那个字。
    public static func initial(of name: String) -> String {
        name.first.map { String($0).uppercased() } ?? "?"
    }
}
