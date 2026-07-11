// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AamuLivechat",
    platforms: [.iOS(.v13), .macOS(.v10_15)],
    products: [
        .library(name: "AamuLivechat", targets: ["AamuLivechat"])
    ],
    targets: [
        .target(name: "AamuLivechat"),
        .testTarget(name: "AamuLivechatTests", dependencies: ["AamuLivechat"])
    ]
)
