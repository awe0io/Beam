// swift-tools-version: 6.2
import PackageDescription

// 纯 Swift 的逻辑层，iOS 和 macOS 都用，在 macOS 上 `swift test`。
// 不依赖 Matrix SDK：官方预编译库没有 macOS 版本，连 Matrix 的那层在 ../BeamMatrix（只有 iOS）。
let package = Package(
    name: "BeamKit",
    // 开发语言和 App 一样写英文（其他语言回落英文）；代码里写中文原句当 key，中英两份表在 Resources/*.lproj。
    defaultLocalization: "en",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "BeamCore", targets: ["BeamCore"]),
    ],
    targets: [
        // 协议（MatrixSession）、格式化、输入校验。
        .target(name: "BeamCore", resources: [.process("Resources")]),
        .testTarget(name: "BeamCoreTests", dependencies: ["BeamCore"]),
    ],
    swiftLanguageModes: [.v6]
)
