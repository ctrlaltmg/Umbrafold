// swift-tools-version:6.4
import PackageDescription

let strict: [SwiftSetting] = [.treatAllWarnings(as: .error)]

let package = Package(
    name: "Umbrafold",
    platforms: [.macOS(.v14)],
    targets: [
        // Settings, file watching, planning and copying. No UI, no networking.
        .target(name: "UmbrafoldCore", swiftSettings: strict),
        // Does the copying, locked into the two folders of one pair.
        .executableTarget(name: "umbrafold-worker", dependencies: ["UmbrafoldCore"], swiftSettings: strict),
        // The menu bar app.
        .executableTarget(name: "Umbrafold", dependencies: ["UmbrafoldCore"], swiftSettings: strict),
        // Speed measurements: swift run -c release umbrafold-bench
        .executableTarget(
            name: "umbrafold-bench",
            dependencies: ["UmbrafoldCore", "umbrafold-worker"],
            swiftSettings: strict
        ),
        .testTarget(
            name: "UmbrafoldCoreTests",
            dependencies: ["UmbrafoldCore", "umbrafold-worker", "sandbox-probe"],
            swiftSettings: strict
        ),
        // Tries to break out of the worker's sandbox. Only used by the tests.
        .executableTarget(
            name: "sandbox-probe",
            dependencies: ["UmbrafoldCore"],
            path: "Tests/sandbox-probe",
            swiftSettings: strict
        ),
    ]
)
