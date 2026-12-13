// 现在只有 SDK 信息，证明 iOS 上链接通了；M1 在这里实现真实的 MatrixSession。
import MatrixRustSDK

/// 链进来的 Matrix SDK 的信息，“我 → 高级”里显示。
public enum MatrixSDKInfo {
    /// 预编译库对应的 matrix-rust-sdk 提交。
    public static var gitSHA: String { sdkGitSha() }
}
