// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Pastry",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Pastry",
            path: "Sources/Pastry",
            // Build the target in Swift 5 language mode: the Swift 6 compiler's
            // strict concurrency isn't worth the friction for AppKit
            // delegate/closure patterns in a small local app.
            swiftSettings: [.unsafeFlags(["-swift-version", "5"])]
        )
    ]
)
