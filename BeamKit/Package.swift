// swift-tools-version: 6.2
import PackageDescription

// 官方预编译的 Matrix SDK（matrix-sdk-ffi）。26.12.11 对应 matrix-rust-sdk
// e80ca8e8f2e1d3de4908219f6a0e34d33fa3d084。它的 xcframework 只有 iOS 真机和
// 模拟器（arm64）两份，没有 macOS，所以只在 iOS 上链接（见 BeamMatrix）。
let matrixSDK: Version = "26.12.11"

let package = Package(
    name: "BeamKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "BeamCore", targets: ["BeamCore"]),
        .library(name: "BeamMatrix", targets: ["BeamMatrix"]),
    ],
    dependencies: [
        .package(url: "https://github.com/element-hq/matrix-rust-components-swift", exact: matrixSDK),
    ],
    targets: [
        // 纯 Swift，不依赖 Matrix SDK：协议、格式化、输入校验。两个平台都能用、能在 macOS 上 swift test。
        .target(name: "BeamCore"),
        // 真正连 Matrix 的那一层。只在 iOS 上依赖 MatrixRustSDK；macOS 上编译成空模块。
        .target(
            name: "BeamMatrix",
            dependencies: [
                "BeamCore",
                .product(
                    name: "MatrixRustSDK",
                    package: "matrix-rust-components-swift",
                    condition: .when(platforms: [.iOS])
                ),
            ]
        ),
        .testTarget(name: "BeamCoreTests", dependencies: ["BeamCore"]),
    ],
    swiftLanguageModes: [.v6]
)
