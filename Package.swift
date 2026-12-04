// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "macos-terminal-setup",
    platforms: [.macOS(.v15)],
    targets: [
        // What more than one program reads: the machine's state, the palette, formatting.
        .target(name: "TerminalKit"),
        // The command you type.
        .executableTarget(name: "status", dependencies: ["TerminalKit"]),
        // What the shell runs for you: the summary when a terminal opens, and the prompt.
        .executableTarget(name: "banner", dependencies: ["TerminalKit"]),
        .executableTarget(name: "prompt", dependencies: ["TerminalKit"]),
        .testTarget(name: "TerminalSetupTests", dependencies: ["status", "TerminalKit", "prompt", "banner"]),
    ]
)
