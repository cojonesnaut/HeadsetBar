// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "HeadsetBar",
    platforms: [.macOS("26.0")],  // Liquid Glass
    targets: [
        // Talks to the headset: lighting over HID, sidetone/mic over CoreAudio, EQ math.
        .target(
            name: "HS80Kit",
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreAudio")]
        ),
        // Shared-memory audio ring used by the driver (C, built separately) and the helper.
        .target(name: "HBShared"),
        // Menu bar app.
        .executableTarget(name: "HeadsetBar", dependencies: ["HS80Kit", "HBShared"]),
        // Background service installed with the driver: ring → EQ → headset.
        .executableTarget(
            name: "HeadsetBarAudioHelper",
            dependencies: ["HS80Kit", "HBShared"],
            linkerSettings: [.linkedFramework("AudioToolbox")]
        ),
        // Command-line tool for testing the headset without the app.
        .executableTarget(name: "hs80ctl", dependencies: ["HS80Kit"]),
    ]
)
