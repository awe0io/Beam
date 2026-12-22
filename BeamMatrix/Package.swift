// swift-tools-version: 6.2
import PackageDescription

// 连 Matrix 的那一层（M1 起：登录、同步、会话、密钥备份），实现 BeamCore 的 MatrixSession。
//
// 官方预编译的 Matrix SDK：matrix-org/matrix-rust-components-swift（模块 MatrixRustSDK，Apache-2.0）。
// 26.12.07 对应 matrix-rust-sdk 190527d7f31d5b5b75b23f3fc03ef9210a4c50ae。它的 xcframework 有
// iOS 真机、模拟器（arm64 + x86_64）和 macOS（arm64 + x86_64），iOS 和 Mac 都用它，静态链接。
// （M0/M1 用的 element-hq 那个是 Element X 专用的，只有 iOS 切片。）
// 仍和 BeamKit 分开：BeamKit 的 `swift test` 不用拉 100 多 MB 的二进制。
let matrixSDK: Version = "26.12.07"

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
        .package(url: "https://github.com/matrix-org/matrix-rust-components-swift", exact: matrixSDK),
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
