// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "DaBinVoiceTools", platforms: [.macOS(.v14)],
    products: [.executable(name: "DaBinVoiceHelper", targets: ["DaBinVoiceHelper"])],
    dependencies: [
        // Exact release + Package.resolved pin the source. No binary TTS normalizer.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.17.7", traits: [])
    ],
    targets: [
        .executableTarget(name: "DaBinVoiceHelper", dependencies: [.product(name: "FluidAudio", package: "FluidAudio")]),
        .testTarget(name: "DaBinVoiceHelperTests", dependencies: ["DaBinVoiceHelper"])
    ], swiftLanguageModes: [.v5]
)
