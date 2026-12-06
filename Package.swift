// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Leaf",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Leaf",
            dependencies: ["LeafTextKit"],
            path: "Sources/Leaf"
        ),
        // The one piece in Objective-C: a text storage as fast as AppKit's (see LeafTextStorage.h).
        .target(name: "LeafTextKit", path: "Sources/LeafTextKit")
    ]
)
