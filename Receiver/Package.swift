// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PocketPadReceiver",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "PocketPadReceiver",
            path: "Sources/PocketPadReceiver"
        ),
        .testTarget(
            name: "PocketPadReceiverTests",
            dependencies: ["PocketPadReceiver"],
            path: "Tests/PocketPadReceiverTests"
        )
    ]
)
