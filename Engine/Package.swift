// swift-tools-version: 6.0
import Foundation
import PackageDescription

/// 非公開フレームワークのリンク情報(.tbd)は SDK の中にあるため、SDK の場所を調べる。
func sdkPath() -> String {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    process.arguments = ["--sdk", "macosx", "--show-sdk-path"]
    process.standardOutput = pipe
    do { try process.run() } catch { fatalError("xcrun を実行できません: \(error)") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let path = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    guard process.terminationStatus == 0, !path.isEmpty else { fatalError("macOS SDK が見つかりません。Xcode を導入してください") }
    return path
}

let frameworks = sdkPath() + "/System/Library/PrivateFrameworks"
let root = Context.packageDirectory

/// 非公開 API の宣言の場所。SiriVoiceCore を読み込むすべてのターゲットに必要。
let privateAPI: [SwiftSetting] = [.unsafeFlags(["-I\(root)/Sources/PrivateInterfaces", "-F\(frameworks)"])]

let package = Package(
    name: "SiriVoiceEngine",
    platforms: [.macOS("26.0")],
    products: [.executable(name: "sirivoice", targets: ["sirivoice"])],
    targets: [
        .target(
            name: "SiriVoiceCore",
            swiftSettings: privateAPI,
            linkerSettings: [
                // 弱リンクにして、フレームワークが無い環境でも起動してエラーを説明できるようにする。
                .unsafeFlags(["-F", frameworks, "-Xlinker", "-weak_framework", "-Xlinker", "SiriTTSService"]),
                .linkedFramework("AVFoundation"), .linkedFramework("AudioToolbox"),
            ]
        ),
        .executableTarget(
            name: "sirivoice", dependencies: ["SiriVoiceCore"], exclude: ["Info.plist"], swiftSettings: privateAPI,
            linkerSettings: [.unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                                           "-Xlinker", "\(root)/Sources/sirivoice/Info.plist"])]
        ),
        .testTarget(name: "SiriVoiceCoreTests", dependencies: ["SiriVoiceCore"], swiftSettings: privateAPI),
    ],
    swiftLanguageModes: [.v5]
)
