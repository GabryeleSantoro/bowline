// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Bowline",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "Bowline", targets: ["Bowline"])],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.99.1"),
    ],
    targets: [
        .target(name: "BowlineCore"),
        .executableTarget(
            name: "Bowline",
            dependencies: ["BowlineCore", .product(name: "SwiftTerm", package: "SwiftTerm")]
        ),
        .testTarget(
            name: "BowlineCoreTests",
            dependencies: ["BowlineCore", .product(name: "SwiftTerm", package: "SwiftTerm")]  // a real emulator for CommandWrap
        ),
    ]
)
