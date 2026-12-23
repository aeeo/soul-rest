// swift-tools-version: 6.0
// 灵魂小憩：macOS Swift 6 菜单栏 App；Windows 端在同目录 windows/（Tauri 2 + Rust）。
// 工具链是 Swift 6，语言模式暂按 v5（与仓库现有 Swift 应用一致），避免 AppKit/SwiftUI 的跨 actor 标注噪声。
import PackageDescription

let package = Package(
    name: "soul-rest",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "soul-rest", targets: ["SoulRestApp"]),
        .executable(name: "soul-rest-cli", targets: ["SoulRestCLI"]),
        .library(name: "SoulRestCore", targets: ["SoulRestCore"]),
    ],
    targets: [
        // 业务核心：GUI 与 CLI 共用；MCP 适配程序通过 CLI 走同一份实现与状态。
        .target(name: "SoulRestCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(
            name: "SoulRestApp",
            dependencies: ["SoulRestCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "SoulRestCLI",
            dependencies: ["SoulRestCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "SoulRestCoreTests",
            dependencies: ["SoulRestCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
