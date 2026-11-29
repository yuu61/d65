// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "D65",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .library(name: "D65Core", targets: ["D65Core"]),
        .library(name: "D65Measurement", targets: ["D65Measurement"]),
        .library(name: "D65Link", targets: ["D65Link"]),
        .library(name: "D65ProbeSupport", targets: ["D65ProbeSupport"]),
        .library(name: "D65Display", targets: ["D65Display"]),
        .library(name: "D65Calibration", targets: ["D65Calibration"]),
        .library(name: "D65Agent", targets: ["D65Agent"]),
        .library(name: "D65Host", targets: ["D65Host"]),
        .library(name: "D65Desktop", targets: ["D65Desktop"]),
        .library(name: "D65MacRuntime", targets: ["D65MacRuntime"]),
        .library(name: "D65WindowsRuntime", targets: ["D65WindowsRuntime"]),
        .executable(name: "d65", targets: ["d65"]),
    ],
    targets: [
        .target(name: "D65Core", resources: [.copy("Resources/CIE")]),
        .target(name: "D65Measurement", dependencies: ["D65Core"]),
        .target(name: "D65ProbeSupport", dependencies: ["D65Measurement"]),
        .target(name: "D65Link", dependencies: ["D65Core", "D65Measurement"]),
        .target(name: "D65Display", dependencies: ["D65Core"]),
        .target(name: "D65Calibration", dependencies: ["D65Core", "D65Measurement", "D65Display"]),
        // Keeps corrections after a session, the same on every desktop platform; each runtime
        // supplies its displays, transfer tables and DDC/CI.
        .target(name: "D65Agent", dependencies: ["D65Calibration", "D65Core", "D65Display"]),
        // The probe host, the same on every desktop platform; each runtime supplies its transport,
        // patch window and display.
        .target(
            name: "D65Host",
            dependencies: ["D65Calibration", "D65Link", "D65Measurement"],
            swiftSettings: [.swiftLanguageMode(.v5)],
        ),
        // What a desktop GUI shares beyond the agent: the session flow and its hand-off with the agent.
        .target(name: "D65Desktop", dependencies: ["D65Agent", "D65Host", "D65Calibration", "D65Core", "D65Display"]),
        .target(
            name: "D65MacRuntime",
            dependencies: ["D65Host", "D65Agent", "D65Calibration", "D65Link", "D65Display"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedFramework("IOKit", .when(platforms: [.macOS]))],
        ),
        .target(
            name: "D65WindowsRuntime",
            dependencies: ["D65Host", "D65Agent", "D65Calibration", "D65Link", "D65Display"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: ["User32", "Gdi32", "Ws2_32", "Dnsapi", "Dxva2", "Shcore"].map { library in
                .linkedLibrary(library, .when(platforms: [.windows]))
            },
        ),
        // The Windows app: a tray agent that holds kept corrections. Windows-only; elsewhere it is a stub.
        // The linker flags make it a GUI program (no console) and embed its manifest (visual styles,
        // per-monitor DPI); the manifest path is relative to the package root, where `swift build` runs.
        .executableTarget(
            name: "D65Windows",
            dependencies: [
                "D65Agent", "D65Calibration", "D65Core", "D65Desktop", "D65Display", "D65Host",
                .target(name: "D65WindowsRuntime", condition: .when(platforms: [.windows])),
            ],
            path: "Apps/D65Windows",
            exclude: ["D65Windows.manifest"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: ["User32", "Gdi32", "Shell32", "Advapi32", "Comctl32", "Comdlg32"].map { library in
                .linkedLibrary(library, .when(platforms: [.windows]))
            } + [
                .unsafeFlags(
                    [
                        "-Xlinker",
                        "/SUBSYSTEM:WINDOWS",
                        "-Xlinker",
                        "/ENTRY:mainCRTStartup",
                        "-Xlinker",
                        "/MANIFEST:EMBED",
                        "-Xlinker",
                        "/MANIFESTINPUT:Apps/D65Windows/D65Windows.manifest",
                    ],
                    .when(platforms: [.windows]),
                ),
            ],
        ),
        .executableTarget(
            name: "d65",
            dependencies: [
                "D65Core", "D65Display", "D65Link", "D65Measurement", "D65Host",
                .target(name: "D65MacRuntime", condition: .when(platforms: [.macOS])),
                .target(name: "D65WindowsRuntime", condition: .when(platforms: [.windows])),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)],
        ),
        .testTarget(name: "D65ProbeSupportTests", dependencies: ["D65ProbeSupport"]),
        .testTarget(name: "D65HostTests", dependencies: ["D65Host"]),
        .testTarget(name: "D65CalibrationTests", dependencies: ["D65Calibration", "D65Link"]),
        .testTarget(name: "D65AgentTests", dependencies: ["D65Agent"]),
        .testTarget(name: "D65DesktopTests", dependencies: ["D65Desktop"]),
        .testTarget(name: "D65CoreTests", dependencies: ["D65Core"]),
        .testTarget(name: "D65LinkTests", dependencies: ["D65Link", "D65Measurement"]),
    ],
)
