// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "kanata-gui-mac",
    platforms: [.macOS(.v14)],
    targets: [
        // Scripts/ and Resources/ are not SwiftPM resources: package-app.sh
        // copies them into the .app (see KanataConstants.bundledScriptsDir).
        .executableTarget(
            name: "KanataGUI",
            path: "Sources/KanataGUI"
        ),
        .testTarget(
            name: "KanataGUITests",
            dependencies: ["KanataGUI"],
            path: "Tests/KanataGUITests"
        ),
    ]
)
