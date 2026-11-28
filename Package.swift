// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "TypeTunes",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "TypeTunes",
            path: "Sources/TypeTunes"
        )
    ]
)
