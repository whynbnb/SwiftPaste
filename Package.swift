// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SwiftPaste",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "SwiftPaste", targets: ["SwiftPaste"])
    ],
    targets: [
        .executableTarget(
            name: "SwiftPaste",
            path: "Sources/SwiftPaste",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedLibrary("sqlite3")
            ]
        ),
        .testTarget(
            name: "SwiftPasteTests",
            dependencies: ["SwiftPaste"],
            path: "Tests/SwiftPasteTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
