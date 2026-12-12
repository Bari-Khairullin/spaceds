// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SpaceDS",
    platforms: [.macOS("26.0")],
    targets: [.executableTarget(name: "SpaceDS", resources: [.copy("Web"), .copy("DeepSeek.png"), .copy("Emblem.png")])]
)
