// swift-tools-version: 6.0
// deskdash: a glanceable dashboard for the Wokyis dock's 5" screen. No dependencies beyond the macOS SDK.
import PackageDescription

let package = Package(
    name: "deskdash",
    platforms: [.macOS(.v14)],
    targets: [
        // CoreGraphics' private virtual display, wrapped in Objective-C for `display.virtualMain`.
        .target(name: "VirtualDisplay", path: "Sources/VirtualDisplay"),
        .executableTarget(name: "deskdash", dependencies: ["VirtualDisplay"], path: "Sources/deskdash"),
        // The updater is assembled separately. Exercise its file transactions without running the agent.
        .target(name: "UpdateCore", path: "Updater", exclude: ["Agent.swift"]),
        // `swift test`: table-driven cases for what parses the files others write (meters, limits). Not built by
        // `swift build` or scripts/build.sh.
        .testTarget(name: "deskdashTests", dependencies: ["deskdash", "UpdateCore"], path: "Tests/deskdashTests"),
    ]
)
