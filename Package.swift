// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Curfew",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Curfew",
            path: "Sources/Curfew"
        ),
        .testTarget(
            name: "CurfewTests",
            dependencies: ["Curfew"],
            path: "Tests/CurfewTests"
        )
    ]
)
