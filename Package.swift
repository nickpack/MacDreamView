// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "MacDreamView",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "GoveeKit", targets: ["GoveeKit"]),
        .library(name: "CaptureKit", targets: ["CaptureKit"]),
        .library(name: "ColourEngine", targets: ["ColourEngine"]),
        .library(name: "SyncEngine", targets: ["SyncEngine"]),
        .executable(name: "govee", targets: ["GoveeCLI"]),
        .executable(name: "capture", targets: ["CaptureCLI"]),
        .executable(name: "MacDreamView", targets: ["MacDreamViewApp"])
    ],
    targets: [
        .target(name: "GoveeKit"),
        .target(name: "CaptureKit"),
        .target(name: "ColourEngine", resources: [.copy("Shaders")]),
        .target(name: "SyncEngine", dependencies: ["CaptureKit", "ColourEngine", "GoveeKit"]),
        .target(name: "DiagnosticSupport"),
        .executableTarget(name: "GoveeCLI", dependencies: ["GoveeKit", "DiagnosticSupport"]),
        .executableTarget(name: "CaptureCLI", dependencies: ["CaptureKit", "ColourEngine", "DiagnosticSupport", "GoveeKit", "SyncEngine"]),
        .executableTarget(name: "MacDreamViewApp", dependencies: ["CaptureKit", "ColourEngine", "GoveeKit", "SyncEngine"]),
        .testTarget(name: "GoveeKitTests", dependencies: ["GoveeKit"]),
        .testTarget(name: "GoveeCLITests", dependencies: ["GoveeCLI", "GoveeKit"]),
        .testTarget(name: "CaptureKitTests", dependencies: ["CaptureKit"]),
        .testTarget(name: "CaptureCLITests", dependencies: ["CaptureCLI", "CaptureKit", "ColourEngine", "SyncEngine"]),
        .testTarget(name: "ColourEngineTests", dependencies: ["ColourEngine"]),
        .testTarget(name: "SyncEngineTests", dependencies: ["SyncEngine", "CaptureKit", "ColourEngine", "GoveeKit"]),
        .testTarget(name: "MacDreamViewAppTests", dependencies: ["MacDreamViewApp", "CaptureKit", "GoveeKit", "SyncEngine"])
    ]
)
