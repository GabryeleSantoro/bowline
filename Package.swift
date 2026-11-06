// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Bastion",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "Bastion", targets: ["Bastion"])],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.99.1"),
    ],
    targets: [
        .target(name: "BastionCore"),
        .executableTarget(
            name: "Bastion",
            dependencies: ["BastionCore", .product(name: "SwiftTerm", package: "SwiftTerm")]
        ),
        .testTarget(name: "BastionCoreTests", dependencies: ["BastionCore"]),
    ]
)
