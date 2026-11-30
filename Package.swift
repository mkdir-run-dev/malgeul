// swift-tools-version: 6.0
import Foundation
import PackageDescription

// third_party/whisper.cpp 는 수정하지 않는다. build-whisper.sh 가 패치(patches/whisper-mmap.patch)를 적용해 빌드한
// dylib 에 링크한다. 헤더는 서브모듈의 원본 것을 그대로 쓴다.
// 패키지 폴더가 곧 저장소 루트다.
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let whisper = root.appendingPathComponent("third_party/whisper.cpp", isDirectory: true)
let whisperBin = root.appendingPathComponent("build/whisper/cmake/bin").path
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
