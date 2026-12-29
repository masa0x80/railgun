// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Railgun",
    platforms: [.macOS("15.4")],
    targets: [
        // OS の UI に依存しないロジック
        .target(name: "RailgunCore"),
        // AppKit / SwiftUI によるアプリ本体
        .executableTarget(
            name: "Railgun",
            dependencies: ["RailgunCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(name: "RailgunCoreTests", dependencies: ["RailgunCore"]),
        .testTarget(
            name: "RailgunTests",
            dependencies: ["Railgun", "RailgunCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
    ]
)
