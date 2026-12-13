import MatrixRustSDK

/// 链进来的 Matrix SDK 的信息，“我 → 高级”里显示。
public enum MatrixSDKInfo {
    /// 预编译库对应的 matrix-rust-sdk 提交。
    public static var gitSHA: String { sdkGitSha() }
}
