// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "DiskCleaner",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "DiskCleaner",
            path: "Sources/DiskCleaner",
            resources: [.process("Resources")]
        )
    ]
)
