// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "CardstockKit",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [
        .library(name: "CardKit", targets: ["CardKit"]),
        .library(name: "CardstockServer", targets: ["CardstockServer"]),
        .executable(name: "cardstock-mcp", targets: ["CardstockMCP"])
    ],
    dependencies: [
        .package(url: "https://github.com/open-spaced-repetition/swift-fsrs.git", revision: "74cb02977ba94dd505aa2a13149238b5f5d48a1b"),
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", revision: "d479249d144cb9a48675bcc076f4465e2dfb9e71"),
        .package(url: "https://github.com/facebook/zstd.git", exact: "1.5.7")
    ],
    targets: [
        .target(name: "CardKit", dependencies: [
            .product(name: "FSRS", package: "swift-fsrs"),
            .product(name: "ZIPFoundation", package: "ZIPFoundation"),
            .product(name: "libzstd", package: "zstd")
        ]),
        .target(name: "CardstockServer", dependencies: ["CardKit"]),
        .executableTarget(name: "CardstockMCP", dependencies: ["CardstockServer"]),
        .testTarget(name: "CardKitTests", dependencies: ["CardKit"], resources: [.copy("Fixtures")])
    ]
)
