// swift-tools-version: 6.0
import PackageDescription

// 同一份业务代码由 App、Widget 扩展和无签名的命令行测试共用。
let package = Package(
    name: "KebiaoCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    targets: [
        .target(name: "KebiaoCore", path: "Core"),
        .testTarget(name: "KebiaoCoreTests", dependencies: ["KebiaoCore"], path: "Tests"),
    ]
)
