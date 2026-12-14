// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "LarkPredict",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "LarkPredictCore", targets: ["LarkPredictCore"]),
        .executable(name: "LarkPredict", targets: ["LarkPredictApp"]),
    ],
    targets: [
        .target(
            name: "LarkPredictCore",
            path: "Sources/LarkPredictCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
            ]
        ),
        .executableTarget(
            name: "LarkPredictApp",
            dependencies: ["LarkPredictCore"],
            path: "Sources/LarkPredictApp"
        ),
        .testTarget(
            name: "LarkPredictCoreTests",
            dependencies: ["LarkPredictCore"],
            path: "Tests/LarkPredictCoreTests"
        ),
    ]
)
