// 真正连 Matrix 的那一层（M1 起：登录、同步、会话、密钥备份）。
//
// 官方预编译的 matrix-rust-components-swift 只有 iOS 的库，没有 macOS，
// 所以 Package.swift 里只在 iOS 上依赖它；macOS 上这个模块是空的，
// Mac 端先用 BeamCore 里的占位实现（方案见 docs/ARCHITECTURE.md“Mac 端的 Matrix SDK”）。
#if canImport(MatrixRustSDK)
import MatrixRustSDK

/// 链进来的 Matrix SDK 的信息，“高级”页显示。
public enum MatrixSDKInfo {
    /// 预编译库对应的 matrix-rust-sdk 提交。
    public static var gitSHA: String { sdkGitSha() }
}
#endif
