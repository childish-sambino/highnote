// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Highnote",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "HighnoteCore"),
        .target(name: "HighnoteUI", dependencies: ["HighnoteCore"]),
        .executableTarget(name: "Highnote", dependencies: ["HighnoteCore", "HighnoteUI"]),
        .executableTarget(name: "highnote-screens", dependencies: ["HighnoteCore", "HighnoteUI"]),
        .executableTarget(
            name: "highnote-tap",
            dependencies: ["HighnoteCore"],
            exclude: ["Info.plist"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                // System audio capture is refused without a usage string, and a bare executable has no bundle to carry one.
                .unsafeFlags([
                    "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                    "-Xlinker", "Sources/highnote-tap/Info.plist",
                ]),
            ]
        ),
        .executableTarget(name: "highnote-pitch", dependencies: ["HighnoteCore"]),
        .executableTarget(name: "highnote-lyrics", dependencies: ["HighnoteCore"]),
        .executableTarget(name: "highnote-melody", dependencies: ["HighnoteCore"]),
        .testTarget(name: "HighnoteCoreTests", dependencies: ["HighnoteCore"], resources: [.copy("Fixtures")]),
    ]
)
