// swift-tools-version: 6.2
import PackageDescription

// 连 Matrix 的那一层（M1 起：登录、同步、会话、密钥备份），实现 BeamCore 的 MatrixSession。
//
// 官方预编译的 Matrix SDK（matrix-rust-components-swift，模块 MatrixRustSDK）。
// 26.12.11 对应 matrix-rust-sdk e80ca8e8f2e1d3de4908219f6a0e34d33fa3d084。它的
// xcframework 只有 iOS 真机和 arm64 模拟器两份，没有 macOS，所以这个包只给 iOS 用，
// 和 BeamKit 分开：SwiftPM 的平台条件依赖只管链接、不管编译，放在一个包里
// `swift test` 在 macOS 上也会去编它而失败。
let matrixSDK: Version = "26.12.11"

let package = Package(
    name: "BeamMatrix",
    platforms: [.iOS(.v26)],
    products: [
        .library(name: "BeamMatrix", targets: ["BeamMatrix"]),
    ],
    dependencies: [
        .package(path: "../BeamKit"),
        .package(url: "https://github.com/element-hq/matrix-rust-components-swift", exact: matrixSDK),
    ],
    targets: [
        .target(
            name: "BeamMatrix",
            dependencies: [
                .product(name: "BeamCore", package: "BeamKit"),
                .product(name: "MatrixRustSDK", package: "matrix-rust-components-swift"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
