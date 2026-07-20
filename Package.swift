// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SwiftPaste",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "SwiftPaste", targets: ["SwiftPaste"])
    ],
    targets: [
        .executableTarget(
            name: "SwiftPaste",
            path: "Sources/SwiftPaste",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        )
    ]
)
