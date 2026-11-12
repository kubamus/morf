// swift-tools-version: 5.9
import PackageDescription

// The application and Finder extension live in the Xcode project. This package
// keeps path handling tests runnable without launching Finder or Ghostty.
let package = Package(
    name: "GhosttyFinderCore",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "GhosttyFinderCore", path: "Shared"),
        .testTarget(name: "GhosttyFinderCoreTests", dependencies: ["GhosttyFinderCore"]),
    ]
)
