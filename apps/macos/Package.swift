// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "LimitLifeboat",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "LimitLifeboatCore", targets: ["LimitLifeboatCore"]),
        .library(name: "LimitLifeboatAppWorkflows", targets: ["LimitLifeboatAppWorkflows"]),
        .executable(name: "LimitLifeboat", targets: ["LimitLifeboat"]),
        .executable(name: "limit-lifeboat", targets: ["LimitLifeboatCLI"])
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.9.4")
    ],
    targets: [
        .target(name: "LimitLifeboatCore"),
        .target(name: "LimitLifeboatSharing"),
        .target(
            name: "LimitLifeboatAppWorkflows",
            dependencies: ["LimitLifeboatCore"]
        ),
        .executableTarget(
            name: "LimitLifeboat",
            dependencies: [
                "LimitLifeboatCore",
                "LimitLifeboatAppWorkflows",
                "LimitLifeboatSharing",
                .product(name: "Sparkle", package: "Sparkle")
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-rpath",
                    "-Xlinker", "@executable_path/../Frameworks"
                ])
            ]
        ),
        // The companion CLI. Depends on Core only — it must never pull in
        // AppKit, Sparkle, or the switch path: `refresh` and `switch` only
        // ask the running app over its control socket. The target is named
        // LimitLifeboatCLI, and the binary limit-lifeboat, because macOS
        // filesystems are case-insensitive by default: a Sources/limitlifeboat
        // directory silently resolves to Sources/LimitLifeboat and steals the
        // app's sources, and a limitlifeboat product overwrites the app's own
        // LimitLifeboat binary in .build. The hyphen also matches the Homebrew
        // cask name.
        .executableTarget(
            name: "LimitLifeboatCLI",
            dependencies: ["LimitLifeboatCore"]
        ),
        // Developer experiment only. Neither shipped executable links the
        // probe, and package-app.sh does not install it.
        .executableTarget(
            name: "ClaudeSetupTokenProbe",
            dependencies: ["LimitLifeboatCore", "LimitLifeboatSharing"],
            path: "Experiments/ClaudeSetupToken/Sources"
        ),
        // Synthetic transfers only. No dependency on Core, the login probe
        // or any provider credential store.
        .executableTarget(
            name: "LifeboatPairingDemo",
            path: "Experiments/ClaudeSetupToken/Pairing"
        ),
        .testTarget(
            name: "ClaudeSetupTokenProbeTests",
            dependencies: ["ClaudeSetupTokenProbe", "LifeboatPairingDemo", "LimitLifeboatCore", "LimitLifeboatSharing"],
            path: "Experiments/ClaudeSetupToken/Tests"
        ),
        .testTarget(
            name: "LimitLifeboatCoreTests",
            dependencies: ["LimitLifeboatCore"]
        ),
        // Runs the built `limit-lifeboat` binary end to end against a fixture
        // store. Depending on the executable target makes SwiftPM build it
        // before the tests run.
        .testTarget(
            name: "LimitLifeboatCLITests",
            dependencies: ["LimitLifeboatCore", "LimitLifeboatCLI"]
        ),
        .testTarget(
            name: "LimitLifeboatAppTests",
            dependencies: [
                "LimitLifeboat",
                "LimitLifeboatAppWorkflows",
                "LimitLifeboatSharing",
                "LimitLifeboatCore"
            ]
        )
    ]
)
