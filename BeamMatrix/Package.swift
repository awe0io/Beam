// swift-tools-version: 6.2
import PackageDescription

// 连 Matrix 的那一层（M1 起：登录、同步、会话、密钥备份），实现 BeamCore 的 MatrixSession。
//
// Matrix SDK：基于官方 matrix-org/matrix-rust-components-swift（模块 MatrixRustSDK，Apache-2.0）
// 的公开分支 awe0io/matrix-rust-components-swift（对应 awe0io/matrix-rust-sdk 分支 beam-26.12.07，
// 在上游 190527d7f31d5b5b75b23f3fc03ef9210a4c50ae 基础上加上加密表情回应与加密取消表情回应）。
// 它的 xcframework 有 iOS 真机、模拟器（arm64 + x86_64）和 macOS（arm64 + x86_64），iOS 和 Mac 都用它，静态链接。
// 仍和 BeamKit 分开：BeamKit 的 `swift test` 不用拉 100 多 MB 的二进制。
let matrixSDK: Version = "26.12.17"

let package = Package(
    name: "BeamMatrix",
    // 开发语言写英文，代码里写中文原句当 key，中英两份表在 Sources/BeamMatrix/Resources/*.lproj（同 BeamKit）。
    defaultLocalization: "en",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "BeamMatrix", targets: ["BeamMatrix"]),
    ],
    dependencies: [
        .package(path: "../BeamKit"),
        .package(url: "https://github.com/awe0io/matrix-rust-components-swift", exact: matrixSDK),
    ],
    targets: [
        .target(
            name: "BeamMatrix",
            dependencies: [
                .product(name: "BeamCore", package: "BeamKit"),
                .product(name: "MatrixRustSDK", package: "matrix-rust-components-swift"),
            ],
            resources: [.process("Resources")]
        ),
        // 用 BeamMac 方案一起跑（project.yml），和 App 共用编好的 SDK。
        .testTarget(name: "BeamMatrixTests", dependencies: ["BeamMatrix"]),
    ],
    swiftLanguageModes: [.v6]
)
