// swift-tools-version: 6.0
// 四野 iOS 核心库。纯 Swift、不依赖 SwiftUI / UIKit，所以能在 Windows 和 Linux 上
// 直接 `swift test`：签名、解析、排序、去重、收藏库这些「出错了没人看得出来」的
// 部分必须能在没有 Xcode 的机器上跑测试。
import PackageDescription

let package = Package(
    name: "SiYeCore",
    platforms: [.iOS("27.0"), .macOS(.v14)],
    products: [
        .library(name: "SiYeCore", targets: ["SiYeCore"]),
    ],
    targets: [
        .target(
            name: "SiYeCore",
            path: "Sources/SiYeCore",
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
        .testTarget(
            name: "SiYeCoreTests",
            dependencies: ["SiYeCore"],
            path: "Tests/SiYeCoreTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)
