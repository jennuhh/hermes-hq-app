// swift-tools-version: 6.2
// [more accurate words] Wraps FluidAudio with `traits: []` (ASR/VAD only), opting out of the bundled
// NemoTextProcessing Rust staticlib (~59 MB archive), TTS backends + LuxTtsG2pResources (~1 MB),
// and speaker diarization. ParakeetWords only uses AsrModels, AsrManager, and TdtDecoderState.
import PackageDescription

let package = Package(
    name: "FluidAudioASR",
    platforms: [.iOS(.v26), .macOS(.v26), .macCatalyst(.v26)],
    products: [
        .library(name: "FluidAudioASR", targets: ["FluidAudioASR"]),
    ],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.3", traits: []),
    ],
    targets: [
        .target(
            name: "FluidAudioASR",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio"),
            ],
            swiftSettings: [
                .unsafeFlags(["-Osize"], .when(configuration: .release)),
            ]
        ),
    ]
)
