// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SiriVoiceStudio",
    platforms: [.macOS("26.0")],
    targets: [
        // 画面に依存しない部分。エンジンのコードは読み込まず、HTTP API だけを使う。
        .target(name: "StudioCore"),
        .executableTarget(name: "SiriVoiceStudio", dependencies: ["StudioCore"]),
        .testTarget(name: "StudioCoreTests", dependencies: ["StudioCore"]),
        .testTarget(name: "StudioAppTests", dependencies: ["SiriVoiceStudio", "StudioCore"]),
    ],
    swiftLanguageModes: [.v5]
)
