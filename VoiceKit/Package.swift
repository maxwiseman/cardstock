// swift-tools-version: 6.2
import PackageDescription

// Keep the optional neural speech runtime out of CardKit and the MCP server.
let package = Package(
    name: "VoiceKit",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [.library(name: "VoiceKit", targets: ["VoiceKit"])],
    dependencies: [
        .package(
            url: "https://github.com/FluidInference/FluidAudio.git",
            revision: "7e73ea3099706a21cf06e478c4440d1e9cdd0830",
            traits: ["TTS", "NemoTextProcessing"])
    ],
    targets: [
        .target(name: "VoiceKit", dependencies: [.product(name: "FluidAudio", package: "FluidAudio")]),
        .testTarget(name: "VoiceKitTests", dependencies: ["VoiceKit"])
    ]
)
