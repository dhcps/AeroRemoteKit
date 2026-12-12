// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AeroRemoteKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "AeroRemoteKit", targets: ["AeroRemoteKit"]),
    ],
    targets: [
        .target(name: "AeroRemoteKit"),
        .testTarget(name: "AeroRemoteKitTests", dependencies: ["AeroRemoteKit"]),
    ]
)
