// swift-tools-version: 6.0
import Foundation
import PackageDescription

// third_party/whisper.cpp 는 수정하지 않고, 이미 있는 Metal 빌드산 dylib 을 그대로 링크한다.
// 패키지 폴더가 곧 저장소 루트다.
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let whisper = root.appendingPathComponent("third_party/whisper.cpp", isDirectory: true)
let whisperBin = whisper.appendingPathComponent("build/bin").path
let ggmlInclude = whisper.appendingPathComponent("ggml/include").path

let package = Package(
    name: "Malgeul",
    platforms: [.macOS(.v14)],
    targets: [
        .systemLibrary(name: "CWhisper", path: "Sources/CWhisper"),
        .executableTarget(
            name: "Malgeul",
            dependencies: ["CWhisper"],
            path: "Sources/Malgeul",
            swiftSettings: [
                .swiftLanguageMode(.v5),
                .unsafeFlags(["-Xcc", "-I\(ggmlInclude)"]),
            ],
            linkerSettings: [
                // 번들(.app)은 Contents/Frameworks 에서, 개발 빌드는 build/bin 에서 dylib 을 찾는다.
                .unsafeFlags(["-L", whisperBin]),
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", whisperBin]),
            ]
        ),
    ]
)
