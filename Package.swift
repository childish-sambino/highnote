// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Highnote",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "highnote-tap",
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
    ]
)
