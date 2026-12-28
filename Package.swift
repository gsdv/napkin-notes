// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "NapkinNotes",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "NapkinNotes",
            path: "Sources/NapkinNotes",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
