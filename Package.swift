// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "FileLane",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "FileLane", targets: ["FileLane"])],
    targets: [
        .systemLibrary(name: "CArchive"),
        .target(name: "FileLaneCore", dependencies: ["CArchive"], resources: [.process("Resources")]),
        .executableTarget(name: "FileLane", dependencies: ["FileLaneCore"]),
        .testTarget(name: "FileLaneCoreTests", dependencies: ["FileLaneCore"]),
        .testTarget(name: "FileLaneTests", dependencies: ["FileLane", "FileLaneCore"])
    ]
)
